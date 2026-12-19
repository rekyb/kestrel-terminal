# Performance design reference

Rules for designing and writing Kestrel code that sits on a performance path. Each rule has a
number so commits, PRs and reviews can cite it ("P7"). Sources and the numbers behind each rule
are in `docs/research/2026-12-19-terminal-performance.md` and `docs/research/2026-12-19-rust-performance.md`.
Rules marked (to verify) rest on a source we could not fully confirm; measure before relying on them.

## Budgets (reference machine: Ryzen 5 5500U, integrated graphics, 16 GB, release build)

| Metric | Budget |
|---|---|
| Launch to first frame | <= 200 ms |
| Keypress to screen, editor mode | <= 1 frame at 60 Hz (16.7 ms including present); CPU work per frame < 4 ms |
| Idle CPU, one tab at the prompt | ~0 % (conhost idles at ~0.9 M cycles/s; that is the bar) |
| Idle memory, one tab | <= 60 MB private working set |
| 50k-line dump | bounded by ConPTY, never by our reader; UI stays responsive |

## The hot paths

1. **Output:** ConPTY read -> byte scan (OSC 133/7) -> parser -> grid -> `Changed` -> snapshot -> runs -> GPUI paint.
2. **Input:** key event -> encode -> PTY writer (raw mode) or editor model (editor mode) -> next frame.
3. **Idle:** nothing runs. Every thread is blocked on a read, a channel or a GPUI event.
4. **Startup:** `main` -> window -> first frame -> shell spawn.

Code on these paths follows every rule below. Code off them (config parsing, profile detection,
menus) follows the clarity-first style rules and only needs to avoid blocking the UI thread.

## Reader thread and locking

- **P1.** Read the PTY into one buffer allocated per session (>= 64 KiB), outside any lock. Never allocate per read.
- **P2.** Take the terminal lock once per read chunk, parse at most 64 KiB per hold, release. Never per byte or per escape sequence.
- **P3.** If the UI holds the lock, keep reading into the buffer (up to 1 MiB) instead of blocking; block only when it is full (Alacritty's `lease` + `try_lock_unfair` pattern on `alacritty_terminal::sync::FairMutex`).
- **P4.** The UI holds the lock only to copy what it needs into an owned snapshot. No layout, shaping, painting, I/O, logging or channel sends while holding it.
- **P5.** The reader keeps draining output while the UI is busy, while closing, and after the child exits. A stalled reader stalls ConPTY and can deadlock `ClosePseudoConsole`.
- **P6.** Start with the std `Mutex` / alacritty's `FairMutex`. Switch to `parking_lot` only after a profile shows contention.

## Byte scanning and parsing

- **P7.** Keep PTY data as `&[u8]`; no UTF-8 validation or `String` until text is needed for display.
- **P8.** Scan for marker boundaries with `memchr`/`memchr2`/`memchr3` (ESC 0x1b, BEL 0x07), and handle the printable run between them in bulk. Build `memmem::Finder`s once and reuse them.
- **P9.** Parsing and grid updates cost far more than rendering (Windows Terminal measured ~85 % vs ~5 %). Optimise the parse path before the renderer.
- **P10.** Cap OSC/DCS payload buffering (4 KiB for titles, cwd and markers; larger only for OSC 52), and drop oversize sequences. Never grow without bound.

## Wakeups and frames

- **P11.** At most one pending `Changed` per session (atomic flag). The UI clears the flag before taking the snapshot, so a change during the draw re-arms it.
- **P12.** The first output after idle reaches the UI at once. Batch only when the stream is saturated: a window of <= 4 ms or 100 events (Zed's figures).
- **P13.** Never draw on a timer. A frame happens because state changed (`cx.notify()`) and nowhere else. No periodic ticks while idle.
- **P14.** Cursor blink is the only allowed timer. It stops when unfocused or hidden and after ~15 s without input. A blink or cursor-only move redraws the cursor and does not rebuild runs or re-shape text.
- **P15.** Honour synchronized output (DECSET 2026). Keep showing the last frame while it is set, flush at 150 ms or 2 MiB, and don't wake the UI for bytes swallowed by a sync update. (Does ConPTY pass 2026 through? To verify.)
- **P16.** In editor mode the keypress path is: key -> editor model -> dirty -> next frame. No debounce, no async hop that costs more than a frame, and no allocation.

## Snapshot and render

- **P17.** Per-frame work is O(visible cells), never O(scrollback). Cull to the viewport first.
- **P18.** Reuse per-frame buffers: keep scratch `Vec`s in the view, `clear()` them (which keeps capacity), and pre-size from the last frame. No `Vec::new()` per frame or per row.
- **P19.** Merge adjacent cells with equal style into one run, and adjacent equal backgrounds into one rect. Shape per run, never per cell.
- **P20.** Skip blank cells and wide-char spacers. Draw box-drawing and block glyphs as rectangles, not shaped text.
- **P21.** Skip rebuilding rows that didn't change (per-row damage from `Term::damage()`, to verify in 0.26). Changes to the selection and cursor need tracking of their own; they are not in damage.
- **P22.** Cache anything computed per cell per frame (contrast checks, font fallback, colour conversions) by key. Hashing and fallback lookups were up to a third of CPU in Windows Terminal's renderer prototype.
- **P23.** Selection text, search and link detection are lazy: computed on demand or throttled (Zed: 100 ms or 5 px on hover). They never go into the per-frame snapshot.
- **P24.** No `format!`, `to_string()` or logging above `trace` inside per-cell or per-row loops.

## Memory

- **P25.** A cell is up to 24 bytes, so scrollback dominates memory: 10k lines x 200 columns = 48 MB, which alone breaks the 60 MB tab budget. Size scrollback with that arithmetic, prefer a byte budget, and measure RSS after filling it.
- **P26.** Keep hot structs small: `u16`/`u32` indices, packed colours, `Box<[T]>` for vectors that don't grow, rare large enum variants boxed. Guard hot types with a size assertion test.
- **P27.** Grow storage lazily and never pre-allocate full scrollback. Background tabs are candidates for freeing or compressing history (Ghostty compresses idle scrollback, to verify).
- **P28.** Keep the glyph atlas and caches bounded, with eviction. Windows Terminal's grow-only atlas broke at 256 MB.

## Tabs, resize, startup, blocks

- **P29.** Background tabs keep parsing, so their grid stays correct, but never snapshot, shape, request frames or own timers.
- **P30.** Coalesce resizes to the latest size. Ignore pixel changes that don't change cols/rows. Resize the `Term` and the PTY together, and expect a repaint burst from ConPTY afterwards.
- **P31.** Startup: show the window and first frame before awaiting anything slow (shell spawn, WSL distro listing, font fallback tables, git). Load fonts and optional panels lazily.
- **P32.** Blocks (M2): use a virtualised variable-height list (GPUI `List`) that measures only the visible blocks plus overdraw. Only the running block may change height between frames. A finished block drops its live parser state and keeps a compact frozen grid (design choice, to validate).

## Rust-level rules for hot code

- **P33.** Make collections iterator-first: no `collect` just to iterate or count, and prefer `extend` and `filter_map`. Slice a row once (`&cells[a..b]`) instead of indexing in the loop.
- **P34.** No `dyn` or `Box` in the parser, scan or snapshot loops; use enums or generics. Use `#[inline]` only on tiny hot functions that cross crates, after profiling, and put `#[cold]` on error paths.
- **P35.** For hot, integer-keyed maps (glyph and style caches) use `rustc_hash::FxHashMap`. The default SipHash is fine elsewhere.
- **P36.** Use `SmallVec` only where a short length is proven (CSI params), and benchmark it.
- **P37.** Release profile candidates, measured one at a time in the benchmark (Task 12): `codegen-units = 1`, `lto = "fat"`, `panic = "abort"` (check GPUI tolerates it), and mimalloc (keep only if private working set and first frame improve). The current profile is `lto = "thin"`, `codegen-units = 4`.

## Measuring

- **P38.** Do not claim a speed-up without numbers. Every change on a hot path records before/after figures in the PR: a benchmark, `scripts/bench.ps1`, or a profile.
- **P39.** Add `divan` benches for parser throughput (MB/s), snapshot time per frame and allocations per frame as the code appears. CI runs `cargo bench -- --test` so they keep compiling.
- **P40.** Profile with symbols: a `[profile.profiling]` that inherits release with `debug = "line-tables-only"`, then `samply record target\profiling\kestrel.exe`.
- **P41.** Memory budget check: `Get-Process kestrel | Select @{n='PrivMB';e={$_.PrivateMemorySize64/1MB}}` after loading 10k lines. Idle CPU check: `Get-Counter '\Process(kestrel)\% Processor Time' -SampleInterval 5 -MaxSamples 6`.
- **P42.** Measure latency as p50 and p99 over many keypresses (Typometer-style), never just the average, and on battery as well as on mains.
