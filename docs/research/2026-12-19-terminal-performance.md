# Terminal performance design reference for Kestrel (Windows, Rust, GPUI, alacritty_terminal)

Legend: every fact was read in the cited source this session unless tagged [unverified] (from memory or a search snippet only) or [derived] (my arithmetic).
Sources abbreviated: ALAC = github.com/alacritty/alacritty (raw master), VTE = github.com/alacritty/vte, GHOST = github.com/ghostty-org/ghostty (raw main), ZED = github.com/zed-industries/zed (raw main), GPUI-CE = docs.rs/crate/gpui-ce/0.3.3/source (community fork of GPUI 0.3; upstream GPUI paths 404 on raw main).

## 1. PTY read loop and lock discipline
- Alacritty reads up to 1 MiB (READ_BUFFER_SIZE 0x10_0000) from the PTY before it forces a sync with the terminal; it holds the term lock for at most 65,535 bytes (MAX_LOCKED_READ) per acquisition. ALAC alacritty_terminal/src/event_loop.rs
- Alacritty pattern: `lease()` reserves the next lock slot for the PTY thread, then `try_lock_unfair()`. If the UI holds it and <1 MiB is buffered, keep reading from the PTY (don't block). Only block (`lock_unfair`) once the 1 MiB buffer is full. Same file.
- Fair lock only on rare paths (sync timeout, child exit). Everything hot is unfair, so the reader can't be starved by the UI and vice versa. Same file.
- Alacritty sends a Wakeup only if `processed > 0` and not all bytes were swallowed by a synchronized update. Same file.
- Ghostty's POSIX read thread: 4 rotating gather buffers x 64 KiB ("empirically chosen on M4 Max"); one batch = one terminal-lock acquisition; a gather thread drains the pty while a parser thread processes. Only the ring metadata is mutex-guarded. GHOST src/termio/Exec.zig
- Ghostty latency rule: batches <1 KiB are delivered immediately on EAGAIN. Only saturated streams (>=1 KiB) get a bridge of up to 3 ms ("well under one display frame"). "Every microsecond we hold this batch is added straight to output latency." Same file.
- Ghostty releases the renderer-state mutex between batches if the renderer is waiting ("hand the renderer state mutex off"). Same file.
- Ghostty's Windows read path is still a 1024-byte blocking ReadFile (not a model to copy). Same file.
- Zed terminal: first PTY event is processed immediately ("lowered latency"); then events are batched for 4 ms or 100 events, whichever first; multiple Wakeups collapse to the latest; one `terminal.update` per batch under a single `lock_unfair()`. ZED crates/terminal/src/terminal.rs
- Zed `sync()` takes the lock once, drains queued events, builds a `Content` snapshot (cells Vec + cursor + selection range, no selection text) while holding it. Selection text is lazy because copying per frame is slow. Same file.
- Alacritty `draw()` collects renderable content into a Vec then "drops terminal as early as possible to free lock"; GPU work happens after unlock. ALAC alacritty/src/display/mod.rs
- Zed merges consecutive Resize events and skips PTY resize for pixel-only changes (avoids SIGWINCH reflow flicker). ZED terminal.rs

## 2. Parsing throughput
- Windows Terminal AtlasEngine PR: VT parsing + buffer management ~85% of CPU vs ~5% for rendering in Terminal. Optimise parse/grid before the renderer. https://github.com/microsoft/terminal/pull/11623
- Ghostty SIMD: scan for ESC in 16/32/64-byte chunks (NEON/AVX2/AVX512); SIMD UTF-8 decode 16.6x scalar; ASCII 7.3x scalar; real `cat` of ASCII ~2x. https://mitchellh.com/writing/ghostty-devlog-006
- Ghostty: ~30% of per-char print time was width lookup; a 3-stage table gave 2.8x ASCII / ~5x random UTF-8. Grapheme-break lookup table <1 KB, ~8x faster. Same URL.
- Ghostty CSI fast path (skip the state machine for common CSI): 1.4x-2x. Same URL.
- kitty throughput (Ryzen 7 PRO 5850U, rendering disabled): ASCII 121.8 MB/s, Alacritty 43.1, WezTerm 16.4, i.e. parser design dominates. https://sw.kovidgoyal.net/kitty/performance/
- foot attributes its vtebench strength to a tuned parser and PGO builds. https://codeberg.org/dnkl/foot/wiki/Performance
- Dan Luu: stdout throughput correlates weakly with latency; most terminals already sink output faster than humans read; optimise tail latency and ^C responsiveness first. https://danluu.com/term-latency/
- Chad Austin (100k-line `cat`, Windows): MinTTY 0.57 s, Windows Terminal 5.25 s, Alacritty 5.75 s, WezTerm 6.2 s, conhost 21.8 s. ConPTY-based terminals are bounded by ConPTY. https://chadaustin.me/2024/02/windows-terminal-latency/
- Windows Terminal PR #11623: glyph hashing was up to 1/3 of CPU; font fallback (MapCharacters) ~85% of CPU on dense Indic text. Cache fallback decisions per codepoint/font. https://github.com/microsoft/terminal/pull/11623

## 3. Synchronized output (DECSET 2026)
- Semantics: while set, keep showing the last completed frame, still parse input; on reset, render latest state. Detect via DECRQM `CSI ? 2026 $ p`. No standard timeout; too-short is no worse than no support. https://gist.github.com/christianparpart/d8a62cc1ab659194337d73e399004036
- alacritty_terminal/vte: SYNC_UPDATE_TIMEOUT = 150 ms, SYNC_BUFFER_SIZE = 2 MiB (abort sync and parse normally if exceeded); only the exact bytes `ESC[?2026h` / `ESC[?2026l` are matched in the sync fast path. VTE src/ansi.rs
- With alacritty_terminal, the event loop's poll timeout comes from `sync_timeout()`; on expiry call `stop_sync` and send Wakeup. ALAC event_loop.rs. (If you use alacritty_terminal's own EventLoop you get this free; if you write your own reader you must replicate it.)
- ConPTY note: whether ConPTY forwards 2026 through is [unverified]; test it.

## 4. Frame pacing / redraw coalescing
- Alacritty FrameTimer: if no frame was drawn for >= one refresh interval, redraw immediately; else wait for the next refresh tick. Request the next frame after swap so GPU completion time counts. ALAC display/mod.rs
- Alacritty scheduler: sorted timer queue; `update()` returns the earliest deadline, so the event loop sleeps until then (no polling). ALAC alacritty/src/scheduler.rs
- GPUI window draws only when `invalidator.is_dirty() || force_render`; otherwise present() only if needed. It keeps presenting the current scene for 1 extra second after last input (to keep ProMotion displays at full rate) and drops arena elements after present "to reduce latency". GPUI-CE src/window.rs
- Zed 120 fps post: render time <4 ms is not enough; frame delivery depends on display link/presentation. Triple-buffer instance data; call present as early as possible; pause the callback for inactive windows. https://zed.dev/blog/120fps
- kitty: `repaint_delay` and `input_delay` trade CPU for latency; low-latency profile = input_delay 0, repaint_delay 2, sync_to_monitor no. Default kitty 23.8 ms vs tuned 10.7 ms avg (Typometer, Linux). https://sw.kovidgoyal.net/kitty/performance/ and https://beuke.org/terminal-latency/
- st waits 8-32 ms for input to go idle before drawing; lower bounds give lower latency but tearing on partial output. https://beuke.org/terminal-latency/
- WezTerm: `max_fps` default 60 (ignored on Wayland). https://wezterm.org/config/lua/config/max_fps.html
- Ghostty: rendering is wakeup-driven (no fixed timer); heavy-read load coalesces render notifications through a timer; invisible surfaces skip cell rebuilds and pause animation; renderer thread priority is lowered ("mostly wasted work"). GHOST src/renderer/Thread.zig, src/termio/Termio.zig
- Windows: DXGI flip-model swap chain + FRAME_LATENCY_WAITABLE_OBJECT, default max latency 1, lowest latency and renders only after each vsync (power saving). Flag must be set at creation and in every ResizeBuffers. https://learn.microsoft.com/en-us/windows/uwp/gaming/reduce-latency-with-dxgi-1-3-swap-chains
- GPUI-CE DirectX: DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, 3 buffers, `Present(0,0)`; no waitable object seen in the excerpt. Instance buffers grow to next_power_of_two; a single atlas shared across draws; device-lost recovery skips the first frame. GPUI-CE src/platform/windows/directx_renderer.rs
- Latency decomposition (Pavel Fatin): vsync adds avg ~8 ms at 60 Hz (up to 17); compositing adds ~8 ms+; double buffering adds a step; keyboard hardware ~14 ms avg; target painting 1-5 ms. https://pavelfatin.com/typing-with-pleasure/
- Windows numbers (Chad Austin, 240 Hz camera): conhost 33 ms, Windows Terminal 1.18 67 ms, Alacritty 62 ms (80x50); WT 1.19 reportedly halves. A 60 Hz budget of 1 frame = 16.7 ms is plausible but ConPTY adds its own hop. https://chadaustin.me/2024/02/windows-terminal-latency/

## 5. Damage tracking / partial redraw
- foot: renders only updated cells (type a char -> 1 cell); scrolling via memmove of last pixmap (or mmap trick); full redraw if scroll >= a page. CPU renderer. https://codeberg.org/dnkl/foot/wiki/Performance
- Alacritty: `TermDamage::Full` or `Partial` per-line damage; forces full damage for bell, hints, search, font change, message bar. Partial swap (`swap_buffers_with_damage`) used only on Wayland/EGL; elsewhere damage is not used to limit GPU work. ALAC display/mod.rs
- Windows Terminal AtlasEngine rewrite: dirty rect tracking, verified with DWM dirty-region heatmap that only the cursor rect is dirty while blinking. https://github.com/microsoft/terminal/pull/14959
- GPUI has no cell-level damage; it redraws the whole scene when dirty. Kestrel's lever is to mark dirty only when the terminal grid or cursor actually changed [derived from window.rs excerpt].
- alacritty_terminal exposes `Term::damage()` / `reset_damage()` (per-line bounds) [unverified here; seen in ALAC display code usage]. Use it to skip content rebuild when only the cursor moved.

## 6. Glyph atlas, shaping, run merging
- Warp: only three GPU primitives (rects, images, glyphs from an atlas); shaders ~200 lines; avg redraw 1.9 ms over a week; claims >144 fps on 4K. https://www.warp.dev/blog/how-warp-works
- AtlasEngine: DirectWrite/D2D used only to rasterise glyphs; D3D draws quads from the atlas; ~3 graphics commands per frame; atlas grow-only (256 MB cap in the prototype -> broke text). Cap and evict. https://github.com/microsoft/terminal/pull/11623
- Zed terminal element: merge adjacent same-colour backgrounds into rects; batch text into `BatchedTextRun` (same font/colour/bg/underline); skip blank cells and wide-char spacers; box-drawing/block glyphs drawn as rects not shaped; per-call contrast cache keyed (fg,bg) because each check costs several powf; pre-sized vectors; viewport cull. ZED crates/terminal_view/src/terminal_element.rs
- GPUI LineLayoutCache: two frame caches (previous/current); lookup hits current, then promotes from previous, else shapes. Key = text + font_size + runs + wrap_width + force_width; borrowed-key lookup avoids allocation. Unused entries vanish after two frames. `force_width` snaps glyph x to the cell width. GPUI-CE src/text_system/line_layout.rs
- Ghostty/kitty both cache glyphs on GPU; kitty sends "only a few bytes" to the GPU per update. https://sw.kovidgoyal.net/kitty/performance/

## 7. Cell memory layout and scrollback
- alacritty_terminal Cell: `char` + fg + bg + u16 flags + `Option<Arc<CellExtra>>`; test asserts size <= 24 bytes. Zero-width chars (max 9), hyperlink, underline colour live in the Arc. ALAC alacritty_terminal/src/term/cell.rs
- [derived] 24 B x 10,000 rows x 200 cols = 48 MB; x 120 cols = 29 MB. That alone can exhaust a 60 MB/tab budget for wide windows. Rows are allocated at the current column width and rows aren't compacted. Consider capping scrollback by bytes, or compressing, or trimming trailing blank cells [unverified whether alacritty_terminal trims].
- Alacritty Storage: ring buffer with a `zero` offset, so scrolling is modular arithmetic with no memmove; scrollback grows lazily in chunks >=1,000 rows (MAX_CACHE_SIZE); shrinking only reduces logical len, memory freed lazily. ALAC grid/storage.rs
- Ghostty pages: one contiguous mmap/VirtualAlloc block per page, zero = empty, offsets not pointers (page clone = one memcpy), Row = 64-bit packed header, cells reference ref-counted style set by id, graphemes in a side bitmap allocator (rare), hyperlinks in a side set. Standard page capacity 215x215 cells with 128 styles; standard pages come from a pool. GHOST src/terminal/page.zig
- Ghostty 1.4 (per changelog via search snippets, not the PR): idle-time scrollback compression cut physical memory 70-90%; default scrollback limit expressed in bytes (10 MB -> 50 MB). [unverified: PR #13264 not read] https://github.com/ghostty-org/ghostty/discussions/8593
- Ghostty renderer thread schedules compression on an idle timer (idle 250 ms, 1 ms steps) and restarts it on PageList activity. GHOST src/renderer/Thread.zig
- Zed terminal defaults: 10,000 scrollback lines, hard cap 100,000. ZED terminal.rs
- kitty: scrollback default 2,000 lines, "memory allocated on demand". https://sw.kovidgoyal.net/kitty/conf/
- Dan Luu memory (2017): alacritty 18 MB, terminal.app 45, iterm2 24, hyper 178. https://danluu.com/term-latency/

## 8. Idle behaviour
- Chad Austin idle CPU (cycles/s focused): conhost ~0.9M, Alacritty ~2.4M, WezTerm ~2.6M (1.6M in background), Windows Terminal ~55M (6.1M background), MinTTY ~120M. He calls this a bug, not a requirement. https://chadaustin.me/2024/02/windows-terminal-latency/
- kitty stops cursor blink after 15 s of keyboard inactivity (`cursor_stop_blinking_after`). https://sw.kovidgoyal.net/kitty/conf/
- Ghostty blink interval 600 ms via timer, acknowledged as "a hack" to improve; draw calls with no state change are cheaper than frame updates. GHOST renderer/Thread.zig
- AtlasEngine: with correct dirty rects a blinking cursor dirties only the cursor rect. https://github.com/microsoft/terminal/pull/14959
- Alacritty timers are an earliest-deadline queue; the loop blocks until the next deadline. ALAC scheduler.rs
- GPUI keeps presenting for 1 s after last input; after that nothing is scheduled. GPUI-CE window.rs. Don't add your own periodic tick.

## 9. ConPTY specifics (Windows)
- `ClosePseudoConsole` can block forever if nobody drains output; keep the reader running (or drain) before closing. Legacy backends may never emit EOF after child exit; ~1 s grace on some. https://docs.rs/crate/conpty-oxide/0.1.2/source/docs/conpty-pitfalls.md
- Output is UTF-8 VT; a read can split a multibyte char; decode across reads (alacritty's parser handles this if fed bytes).
- Resize makes the host re-emit the current screen on output; expect a burst and a repaint after each resize. Same source.
- `PSEUDOCONSOLE_INHERIT_CURSOR` makes the host send `ESC[6n` and suspend input until answered; avoid it or reply. Same source.
- PASSTHROUGH_MODE exists in ConPTY discussions (microsoft/terminal #1173/#1985); I did not verify its current availability or throughput effect. [unverified]
- Large dumps are ConPTY-bound; our reader must never be the bottleneck (see section 1).

## 10. Multi-tab, background tabs, resize, startup
- Ghostty: invisible surfaces skip cell rebuild and pause animation; background render priority lowered. GHOST renderer/Thread.zig
- GPUI: pause frame callback for inactive windows (Zed 120fps post). https://zed.dev/blog/120fps
- Chad Austin: WezTerm background idle still 1.6M cycles/s; conhost 0. Background must be near zero. (URL as above)
- Resize: Zed coalesces consecutive resize events; GPUI List invalidates all measured heights on width change then re-measures only visible. ZED terminal.rs; GPUI-CE elements/list.rs
- Startup tricks (lazy font fallback, deferring shell spawn until after first frame, async font enumeration): [unverified]; no primary source read. Measure first-frame with your own timestamps.

## 11. Blocks UI and virtual lists
- Warp: shell precmd/preexec hooks emit a custom DCS with encoded JSON; one separate grid (forked from Alacritty) per command+output so later output can't overwrite earlier blocks. Input editor is a SumTree/rope CRDT. https://www.warp.dev/blog/how-warp-works
- GPUI `List`: SumTree of items, each `Unmeasured` or `Measured{height}`; summary tracks count and height so seek by index or pixel is O(log n); scroll anchor is (item_ix, offset_in_item); measures only visible items plus an `overdraw` margin; width change clears all heights; off-screen items must not change height unless you call splice/reset; `measure_all()` is costly on first frame. GPUI-CE src/elements/list.rs
- Block grid height is known cheaply only if you cap/track rows; a running block mutates height every PTY batch, so `splice` that block each frame [derived].
- Per-block grids cost one `Term` per block (scrollback structures, damage state). Whether to drop to a compact frozen representation after completion: not read anywhere; design choice [unverified]. Ghostty's compressed pages are the closest precedent.

## 12. Benchmarking
- vtebench: measures only PTY read speed (stdout of each benchmark as payload); not frame rate or latency; README warns against concluding overall performance. https://github.com/alacritty/vtebench
- kitty `kitten __benchmark__` suppresses rendering by default (`--render` enables). Throughput without rendering is not what users see. https://sw.kovidgoyal.net/kitty/performance/
- Latency: Typometer (software only, screen capture; Fatin 200 chars, 150 ms gap) or a high-speed camera and frame counting (Chad Austin, "Is It Snappy?"). Dan Luu used 10,000 keypresses at ~10 per second, compared 50th and 99.9th percentile, and tested under load and idle. https://pavelfatin.com/typing-with-pleasure/, https://chadaustin.me/2024/02/windows-terminal-latency/, https://danluu.com/term-latency/
- Test on battery and weak hardware; latency can rise sharply. Pavel Fatin (URL above).
- Debug aids: foot render-timer OSD; Alacritty damage highlight; Atlas ATLAS_DEBUG_SHOW_DIRTY; Metal HUD. Build an equivalent frame-time OSD and dirty-rect overlay early.

---
# Rules for Kestrel (checkable)
1. Reader thread never parses under a lock held across a blocking read: read -> then lock -> parse <= 64 KiB -> unlock; use `try_lock` first and keep reading into a <= 1 MiB buffer if the UI holds it (Alacritty pattern).
2. Use unfair locks (or a snapshot handoff) between reader and UI; the UI may never hold the term lock across GPU work. Copy what you need into a snapshot and release.
3. Read buffer per session >= 64 KiB, allocated once; no per-read allocation. ConPTY read loop must keep draining even while the UI is busy or closing.
4. First bytes after idle go to the UI immediately (no 4 ms wait); only batch when the stream is saturated (>=1 KiB per read). Batching window <= 4 ms, <= 3 ms for output-side bridging.
5. Redraw notifications coalesce: at most one pending "changed" flag per session (atomic bool / capacity-1 channel); the UI clears it before snapshotting, so changes during a draw re-arm it.
6. Never draw on a timer. Draw = dirty flag + frame callback. No periodic ticks while idle; cursor blink must be the only timer, off when unfocused/hidden and stopped after ~15 s of inactivity.
7. Cursor blink or cursor-only change must not rebuild cell runs or re-shape text; only cursor quad changes (verify idle CPU ~0% with blink off and a profiler).
8. Honour DECSET 2026: hold rendering while set, cap at 150 ms and 2 MiB, flush on timeout. Use alacritty_terminal's sync machinery; don't count swallowed bytes as a reason to wake the UI.
9. Keypress path in editor mode: key -> write to PTY/editor model -> dirty -> next frame. No async hop >1 frame, no debounce, no layout of off-screen content, no allocation on the hot path.
10. Per frame, work is O(visible cells), never O(scrollback). Cull to viewport, reuse Vecs (clear, don't reallocate), pre-size from last frame's lengths.
11. Merge cells into runs (same font/colour/bg/attrs) and background rects before shaping; shape per run, never per cell. Skip blanks and wide-char spacers; draw box/block glyphs as geometry.
12. Cache shaping across frames (GPUI LineLayoutCache keys: text, size, runs, force_width); keep the glyph atlas bounded with eviction (AtlasEngine's grow-only atlas broke at 256 MB).
13. Cache colour-contrast and font-fallback results by key; a hash on every cell per frame is a known hotspot (1/3 of CPU in Atlas prototype).
14. Treat 1 frame at 60 Hz = 16.7 ms as the whole budget including present: your CPU frame should be < 4 ms (Zed/Warp reach 2-4 ms); measure p99, not average.
15. Create the DXGI swap chain flip-model with the frame-latency waitable flag if GPUI allows it (default max latency 1); otherwise verify GPUI's Present(0,0)+3 buffers doesn't add >1 frame by camera/Typometer-style test. [GPUI's own choice; check upstream, not the CE fork]
16. Background tabs: parse input (so the grid stays correct) but never snapshot, shape, or request frames; hidden tabs skip cell rebuild entirely and don't own timers or GPU buffers.
17. Memory: 24 B/cell x rows x cols dominates (48 MB at 10k x 200). Budget scrollback in bytes, not lines; allocate lazily; trim/limit very wide rows; consider freeing or compressing history of idle/background tabs.
18. Resize: coalesce to the last size (drop pixel-only changes that don't change cols/rows); expect a ConPTY repaint burst; don't reshape scrollback eagerly.
19. Never block shutdown: drain ConPTY output before `ClosePseudoConsole`, run close on a worker, don't rely on EOF after child exit.
20. Blocks: virtualise with a variable-height list that stores (index, offset) as anchor, measures only visible + overdraw, and invalidates cached heights only on width change; the single running block is the only one allowed to change height per frame.
21. A completed block should release its live-terminal machinery (parser state, damage tracking) and keep only a compact frozen grid; only the active block owns a live `Term` [design suggestion; not from a source].
22. Keep selection text, search and hyperlink detection lazy and throttled (Zed: 100 ms / 5 px hover throttle); never in the per-frame snapshot.
23. Startup: show the window and first frame before spawning/awaiting the shell, font fallback tables, or tree scan; load fonts lazily; record a first-frame timestamp in release builds. [unverified techniques; budget is <=200 ms]
24. Ship a perf harness before features: vtebench-style PTY throughput (renderer on and off), 50k-line `cat` time versus ConPTY-only baseline, 10k-keypress latency histogram (p50/p99.9), idle CPU over 60 s, RSS per tab after 10k lines, and a frame-time/dirty-rect overlay.
25. Regression guards: assert `size_of::<Cell>() <= 24`-style tests for your own hot structs; log frame time at debug level; fail CI on a throughput or idle-CPU regression threshold you set from a baseline run.
