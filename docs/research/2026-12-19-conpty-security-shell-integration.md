# Kestrel research: ConPTY, security, shell integration, testing
Legend: [V] = read in a fetched source this session. [M] = from memory/secondhand, NOT verified; check before relying.

## 1. ConPTY
- [V] Before calling ClosePseudoConsole, either close the output pipe or keep reading it until after the call returns. Older Windows waits indefinitely otherwise. https://learn.microsoft.com/en-us/windows/console/closepseudoconsole
- [V] Win11 24H2 (build 26100)+ ClosePseudoConsole returns immediately; earlier builds block. Support both. Same URL.
- [V] Never call ClosePseudoConsole from the reader thread unless the output pipe is already closed. Run it on a separate thread, or from the owner thread while the reader keeps draining. Same URL.
- [V] After closing, the end of output is signalled by the pipe closing. Keep reading until it errors/EOFs; that is the "all clients gone" signal. Same URL.
- [V] Before 24H2, reader EOF may never arrive after the child exits (EOF only on pseudoconsole release). ReleasePseudoConsole exists on 26100+; detect via GetProcAddress, not build number. https://docs.rs/crate/conpty-oxide/0.1.2/source/docs/conpty-pitfalls.md (third-party crate doc, not MS)
- [V] Do not rely on reader EOF to detect child exit. Wait on the process handle, then GetExitCodeProcess (259/STILL_ACTIVE can be a real code). Same pitfalls doc.
- [V] Keep the input-pipe write half alive for the whole session. Dropping it is treated as a closed console and kills the child (0xC000013A). Same pitfalls doc; also Vim PR https://groups.google.com/g/vim_dev/c/ddUxtxSQdEQ
  -> Kestrel: the writer thread must own the writer until session teardown; don't drop it on "stdin EOF" semantics.
- [V] Put the child in a Job Object (KILL_ON_JOB_CLOSE) so descendants die with the session. Same pitfalls doc. [M: portable-pty does not do this for you]
- [V] CreatePseudoConsole pipes must be synchronous handles (no overlapped). https://learn.microsoft.com/en-us/windows/console/createpseudoconsole
- [V] The HPCON must be closed with ClosePseudoConsole; streams are UTF-8 text interleaved with VT. Same URL.
- [V] PSEUDOCONSOLE_INHERIT_CURSOR: conhost sends a DSR (ESC[6n) on hOutput and waits for a reply on hInput; if you do not answer on a background thread, the session hangs. Same URL. Default recommendation: don't set it (portable-pty 0.9 doesn't expose it as far as I know [M]); answer ESC[6n anyway.
- [V] UTF-8: reads can split multibyte chars and escape sequences. Feed bytes straight to the vte parser (it handles split input) rather than String::from_utf8 per read. Pitfalls doc #11. vte 0.14.1/unreleased fixes grapheme-split-across-advance crashes: https://raw.githubusercontent.com/alacritty/vte/master/CHANGELOG.md -> pin a recent vte via alacritty_terminal 0.26.
- [V] A resize makes the host repaint the screen onto the output stream. Don't treat the repaint as new scrollback; expect cursor-home + redraw bursts. Pitfalls doc #11. [M: ConPTY also does its own reflow of its internal buffer, which can differ from your grid's reflow; prefer your grid as source of truth and resize both together.]
- [V] Bundled conpty.dll and OpenConsole.exe must be a matched pair; inbox ConPTY can be years older than Windows Terminal's. Pitfalls doc #4/#5; https://github.com/microsoft/terminal/issues/13710
  -> Behaviour of OSC passthrough differs per Windows build. Test on both inbox conhost and a bundled OpenConsole if you ever ship one.
- [V] ConPTY historically mangled unknown OSC (incl. OSC 133): caused prompt flicker in nushell, in WT and WezTerm. Fixed for WT in PR #14677 (1.18), regressed in 1.20 (issue #16769). https://github.com/microsoft/terminal/issues/13710
  -> Kestrel: assume OSC 133/7/633 may arrive late, reordered relative to the text/cursor moves, or duplicated. Never assume marker position == cursor position at arrival time.
- [V] OSC 52 passthrough through ConPTY was fixed (ConPTY ignores it so it reaches the host terminal): https://github.com/microsoft/terminal/issues/2946 (secondhand summary; read the thread to confirm).
- [M] ConPTY passthrough mode (no ConPTY re-rendering) is tracked in https://github.com/microsoft/terminal/issues/1985; not generally available, don't depend on it.
- [M, UNVERIFIED] ConPTY at startup emits mode sets (e.g. ?9001h win32-input-mode, ?1004h focus) and expects the host to send win32-input-mode key encodings when 9001 is enabled. Decide: honour 9001 (encode keys as CSI Vk;Sc;Uc;Kd;Cs;Rc _) or ignore it; plain VT input also works for most keys. I could not find a primary source in this session; see spec https://github.com/microsoft/terminal/blob/main/doc/specs/%234999%20-%20Improved%20keyboard%20handling%20in%20Conpty.md (URL from search results, not fetched).
- [V] portable-pty: dropping the writer sends EOF explicitly in newer versions; examples were changed to avoid deadlocks (wezterm issue https://github.com/wez/wezterm/issues/1396 open; the changelog claim is secondhand). Check portable-pty 0.9 source for Drop of MasterPty/Writer before designing shutdown.
- Shutdown order recipe (derived from the above, [V] components):
  1. signal writer thread to stop but keep handle until step 4; 2. kill job / child (or send exit); 3. keep reader thread draining; 4. call ClosePseudoConsole from a non-reader thread (portable-pty: drop master on teammate thread); 5. join reader after pipe EOF/err; 6. drop writer.

## 2. Terminal security
- [V] CWE-150: escape/control sequences in output that the emulator acts on are a weakness class. https://cwe.mitre.org/data/definitions/150.html
- [V] Title-injection class: set title via OSC/CSI, then request title report so it is echoed to the pty as input -> command injection. Terminology CVE-2015-8971 (newline in title); Ghostty CVE-2024-56803 (title set + report). https://launchpad.net/bugs/cve/CVE-2015-8971 , https://www.incibe.es/en/incibe-cert/early-warning/vulnerabilities/cve-2024-56803 , write-up https://www.cyberark.com/resources/threat-research-blog/dont-trust-this-title-abusing-terminal-emulators-with-ansi-escape-characters (redirected; content not read)
  -> Rule: do NOT implement title reporting (CSI 21 t / 20 t), or if you do, never emit controls/newlines. Check what alacritty_terminal does with Event::TitleRequest / ClipboardLoad / TextAreaSizeRequest and respond with nothing or sanitized data.
- [V] iTerm2 CVE-2019-9535 (tmux integration, crafted output -> command exec; fixed 3.3.6). https://nvd.nist.gov/vuln/detail/CVE-2019-9535
  -> Rule: no feature that turns output bytes into commands sent to the shell/OS.
- [M, UNVERIFIED] xterm CVE-2008-2383 (DECRQSS echoing attacker text) and xterm title/font query injections; not confirmed by search. Rule stands: answerback/DECRQSS/DECRQM replies must be fixed-format, never contain attacker text.
- [V] Bracketed paste: strip/refuse embedded ESC[201~ (and ESC[200~) in pasted text before wrapping; also strip other C0 controls if not in bracketed mode. Discussion + st proposal: https://lists.suckless.org/dev/2505/35854.html ; xterm paste64: https://invisible-island.net/xterm/xterm-paste64.html . PuTTY/MinTTY/Xshell CVE claim is secondhand [M].
  -> Kestrel editor mode: pasted multi-line text goes into the editor buffer, not straight to the shell; only send on explicit submit.
- [V] OSC 8: show the real URI before opening; require Ctrl+click or menu, no plain click; allow-list schemes (http, https, mailto, maybe file); confirm others; for file:// compare host to gethostname() and refuse mismatches; cap URI ~2083 bytes, id <=250 bytes; only bytes 32-126. https://gist.github.com/egmontkob/eb114294efbcd5adb1944c9f3cb5feda
- [M, UNVERIFIED] OSC 52: default to write-only with a size cap (e.g. 100 KB) and optionally a user prompt; refuse read (query `?`) by default because it lets any program (or ssh remote) exfiltrate the clipboard. xterm ctlseqs documents allowWindowOps/selection ops: https://invisible-island.net/xterm/ctlseqs/ctlseqs.html (not fetched).
- [V partial] vte parser has had OOB/infinite-loop fixes for DCS >16 params and subparams (0.7.1, 0.11.0), so keep vte current; no OSC length cap in the changelog. https://raw.githubusercontent.com/alacritty/vte/master/CHANGELOG.md
  -> Rule: cap OSC/DCS payload (e.g. 4 KiB for title/cwd/133, 64 KiB-1 MiB for 52/images), drop the sequence on overflow, never grow unbounded. Check how alacritty_terminal 0.26 bounds the OSC buffer [not verified].
- Rules (design, no single source): never execute/open anything from output; sanitize titles (strip C0/C1/bidi controls) before display; cap scrollback and per-line length; rate-limit bell/title changes; treat OSC 7 path and OSC 133 data as untrusted (use only for display/new-tab cwd, validate path exists, don't shell-interpolate).
- Rule: OSC 633;E command lines are spoofable; VS Code uses a nonce so only the integration script can set them. Use a per-session random nonce in your own markers. https://code.visualstudio.com/docs/terminal/shell-integration

## 3. Shell integration
- [V] OSC 133 semantics (Windows Terminal doc): A = prompt start, B = prompt end/command start, C = command output start (command executed), D;<exit> = command finished (exit code optional; D without code leaves default). ST may be ESC\ or BEL. https://learn.microsoft.com/en-us/windows/terminal/tutorials/shell-integration
- [V] FinalTerm original spec / freedesktop semantic-prompts proposal (aid=, cl=, k= options) could not be fetched (Anubis block): https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md . Treat options as UNVERIFIED; ignore unknown `;key=val` params.
- [V] Windows Terminal reads cwd from OSC 9;9;<Windows path> (ConEmu), requires Windows path (wslpath -w / cygpath -w for WSL/Git Bash). Same WT doc. WezTerm uses OSC 7 (file://host/path), forward slashes, FileSystem provider only. https://wezterm.org/shell-integration.html
  -> Kestrel: accept both OSC 7 and OSC 9;9; normalise to a Windows path; for WSL map /mnt/c and \\wsl$ paths.
- [V] PowerShell: wrap the existing `prompt` function (stash $function:prompt, call it between A and B) so oh-my-posh etc. keep working; emit D;<exit> at the start of the next prompt; skip D on first prompt; track history id to decide if a command really ran. WT doc (Oh My Posh section). 
- [V] Starship + PowerShell: emit cwd marker from Invoke-Starship-PreCommand hook, since Starship owns prompt. https://wezterm.org/shell-integration.html . Fish+Starship: wrap fish_prompt, drop trailing newline. WT doc.
- [V] bash: needs >= 4.4 for PS0 (C marker); use PROMPT_COMMAND for D (capture $? first!) and wrap PS1 in \[ \] to avoid line-length miscounting; preexisting PROMPT_COMMAND/PS0/PS1/PS2 may conflict (prepend/append to PROMPT_COMMAND instead of replace -> [M] VS Code script does this). Empty PS2 or it corrupts long commands. WT doc.
- [V] zsh: precmd (D then A), zle-line-init (B, only if $CONTEXT==start), preexec (C), chpwd (cwd). Transient prompts (powerlevel10k etc.) break B. WT doc.
- [V] cmd: only via PROMPT env var `$e]133;D$e\$e]133;A$e\...$P$G$e]133;B$e\`; no exit code available. WT doc. Wrap %PROMPT% rather than replacing. Clink needs separate handling (wezterm doc).
- [V] VS Code injects automatically by args/env when it launches the shell (not in sub-shells); manual install = source a script guarded by TERM_PROGRAM check; script launch via `code --locate-shell-integration-path` is slow (Node startup) so hardcode path. https://code.visualstudio.com/docs/terminal/shell-integration
  -> Kestrel: launch pwsh with `-NoExit -Command ". '<our.ps1>'"` after profile? [M: VS Code uses -noexit -command with dot-sourcing after profile load; verify in vscode repo src/vs/platform/terminal/node/terminalEnvironment.ts and shellIntegration.ps1 - not fetched]. bash: --rcfile wrapper that sources ~/.bashrc then ours. zsh: ZDOTDIR trick. fish: XDG_DATA_DIRS. [M]
  -> Always: set KESTREL_SHELL_INTEGRATION env var; our script bails if already loaded; chain, never replace, user hooks; keep user profile running.
- [V] Nested shell / ssh / sub-shell: automatic injection does not apply; VS Code tells users to install manually in the nested shell's rc. Plugins can opt out by unsetting VSCODE_SHELL_INTEGRATION. Same VS Code doc.
  -> Kestrel: inherit env var so nested bash/pwsh sources the same script idempotently (guard against double-wrapping PS1/prompt); markers from inner shell nest naturally: treat D of inner command + next A as authoritative, never keep a stack of "open" commands.
- [V] VS Code OSC 633: A,B,C,D[;exit],E;<cmdline>[;nonce], P;Cwd=...; expected order A,B,E,C,D; escape \xAB and \\ in cmdline; also accepts 133/1337 with reduced features. Same VS Code doc.
- [V] VS Code warns ConPTY can misplace sequences so decorations jump until heuristics correct. Same doc.
  -> Kestrel: record marker positions in the grid when the *next printable output* lands (or on A/B boundary using cursor at processing time) and re-anchor on resize; tolerate A arriving after prompt text was already drawn.
- [V] Editor-mode/raw-mode switch: use B (prompt ended) -> editor mode; C -> raw mode (command running/fullscreen app); D/A -> back. Alt-screen enter (?1049h) should force raw mode regardless of markers. [design suggestion]
- [M] Environment guard: only emit markers when env var set (WT bash script uses __IS_WT) so ssh to remote doesn't print garbage.

## 4. Testing
- [V] vttest (interactive; Dickey): https://invisible-island.net/vttest/vttest.html . esctest (non-interactive, per-sequence unit tests, needs DECRQCRA, known-bug lists per terminal): https://github.com/gnachman/esctest (GitHub copy; project moved to freedesktop GitLab per search result).
- [M] alacritty_terminal itself ships ref tests (recorded input -> expected grid JSON, `alacritty/tests/ref`); copy that pattern: feed bytes, dump grid text+attrs, compare to golden file. Not fetched.
- Rules (design): golden tests = byte stream fixture -> grid snapshot (insta/expect-test); include split-at-every-byte variants of each fixture (chunking invariance); include resize-during-output; record real ConPTY output for pwsh/cmd/bash prompts as fixtures.
- Rules: cargo-fuzz target feeding arbitrary bytes into your Processor+Term (with random resize/scroll/selection ops); assert no panic, bounded memory, bounded time. vte's changelog shows real param/OOB bugs found this way [V partial]. No fuzzing docs for vte/alacritty found [not verified].
- Rule: security regression tests: feed title-report/DECRQSS/OSC 52 read/paste-end-marker payloads and assert pty-bound writes are empty or fixed-format.
- Rule: property test marker handling: any interleaving/duplication/drop of A/B/C/D must leave the state machine in a valid state and never panic.

## Not verified / gaps
- win32-input-mode details, ConPTY startup query behaviour, OSC 52 policy source, xterm CVE-2008-2383, DECRQSS CVEs, VS Code exact injection args, FinalTerm option semantics, portable-pty 0.9 Drop behaviour, alacritty_terminal OSC buffer limits, MS spec docs for passthrough.
- The conpty-oxide doc is a third-party crate's notes (good but not Microsoft).
