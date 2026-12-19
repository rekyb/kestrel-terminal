# Rust performance research for Kestrel Terminal (Windows, GPUI)

Legend: PB = https://nnethercote.github.io/perf-book/ (chapter given). "[unverified]" = not read in a source this session (from memory).
Pages actually fetched: PB build-configuration, heap-allocations, profiling, standard-library-types, io, inlining, type-sizes, bounds-checks, iterators, hashing, parallelism, machine-code; samply README; mimalloc README; memchr docs; divan README; crossbeam-channel README.
NOT read: Nethercote's compiler-speedup posts (one URL 404'd), PB benchmarking/linting chapters, Criterion docs, Superluminal, WPA, tracy, cargo-flamegraph docs, parking_lot docs, SmolStr/CompactString docs.

## Build / release profile (PB build-configuration.html)
- `[profile.release] codegen-units = 1`, `lto = "fat"`, `panic = "abort"`: typically faster and smaller; costs compile time. LTO can give 10-20%+. `panic=abort` rules out catch_unwind (check GPUI / dependencies do not need it). Benchmark each change separately.
- `opt-level = "s"/"z"` shrinks the binary but may slow runtime; irrelevant to the 60 Hz path, so keep opt-level 3 for hot crates [unverified: per-package overrides via `[profile.release.package.<crate>]`].
- PGO gives ~10%+ but needs setup (`cargo-pgo`); defer until M-late. Startup effect [unverified].
- `-C target-cpu=native` breaks distribution to other CPUs: don't ship it.
- Keep debug info for profiling; don't `strip = "symbols"` on the profiling build. Use a separate profile:
  ```toml
  [profile.profiling]
  inherits = "release"
  debug = "line-tables-only"   # PB profiling.html; samply README suggests debug = true
  ```
- Faster linker (lld) is compile-time only (PB build-configuration).
- Optional for profiling: `RUSTFLAGS="-C force-frame-pointers=yes"`, `-C symbol-mangling-version=v0` (PB profiling.html).

## Allocator (PB build-configuration + mimalloc README)
- Alt allocator "can greatly improve speed and reduce memory", costs binary size/compile time. Setup:
  ```rust
  #[global_allocator] static A: mimalloc::MiMalloc = mimalloc::MiMalloc;
  ```
- mimalloc: ~0.2% metadata overhead, purges empty pages to the OS (https://github.com/microsoft/mimalloc). Windows purge uses MEM_DECOMMIT. `MIMALLOC_PURGE_DELAY` default 1000 ms; 0 = lower RSS but slower. These are env vars; setting them in-process before first alloc is awkward [unverified].
- `MIMALLOC_ARENA_EAGER_COMMIT=1` needed on Windows for eager commit; claimed to raise commit not RSS. Don't enable large OS pages (need privilege, can't be purged).
- Measure Private Working Set with and without mimalloc against the 60 MB budget; default Windows heap may be competitive for a low-alloc app. [unverified: no figures read]

## Heap allocations (PB heap-allocations.html)
- Only optimise allocs if a profiler shows malloc/free hot; find sites with DHAT/dhat-rs.
- Reuse buffers: declare outside loop, `clear()` keeps capacity; pass `&mut Vec`; keep a scratch Vec in the struct.
  ```rust
  // before: let mut runs = Vec::new();   // every frame
  // after:  self.scratch.clear(); /* fill self.scratch */
  ```
- `Vec::with_capacity` / `String::with_capacity`; unpreallocated growth is 0→4→8→16→32.
- `clone_from` reuses the destination allocation: `dst.clone_from(&src)`.
- `format!` always allocates; use literals, or `write!` into a reused String [write! is mine, [unverified]].
- `read_line` into a reused String + `clear()` instead of `lines()`.
- `SmallVec<[T; N]>` / `ArrayVec` for many short vecs; can be slower/larger, benchmark. `smartstring` inline <24 bytes. CompactString/SmolStr [unverified].
- `Cow<'static, str>` to mix static and built strings without allocating.
- `Rc/Arc`: avoid for rarely-shared data; clone only bumps the count.
- `Rc/Arc::make_mut` = clone-on-write (PB standard-library-types.html): useful for handing an `Arc<Snapshot>` to the UI.

## Type sizes / layout (PB type-sizes.html)
- Check with `size_of` / `-Zprint-type-sizes` (nightly). Types >128 bytes are memcpy'd.
- Use u32/u16/u8 for indices; `Box<[T]>` for non-growing vecs (3 words → 2); `ThinVec` for often-empty vecs.
- Box rare big enum variants. Add `static_assertions::assert_eq_size!` on hot types (e.g. Cell), gated `cfg(target_arch = "x86_64")`.
- Cell struct small (char/u32 + packed fg/bg index or rgb + flags u8/u16) so a grid of rows × cols stays cache-dense. Struct-of-arrays for grid: [unverified, not in PB].

## Iterators / bounds checks / inlining (PB iterators, bounds-checks, inlining)
- Don't `collect` then iterate; return `impl Iterator`. `extend` instead of collect+append. `filter_map` over filter+map. `chunks_exact` over `chunks`. Avoid `chain` in hot loops.
- Bounds checks: iterate, or slice before the loop (`let row = &cells[a..b];`), or assert ranges; `get_unchecked` last resort.
- `#[inline]` only on tiny fns / single call sites; not transitive; `#[inline(always)]` hot variant + `#[inline(never)]` cold wrapper; move rare code to `#[cold]` fns. Measure; inlining is unpredictable.
- Avoid `dyn` in hot loops [unverified, not in the pages read; common guidance: use generics/enums in the parser state machine].
- Inspect asm of tiny hot code with cargo-show-asm or godbolt (PB machine-code.html).

## Hashing (PB hashing.html)
- Default SipHash is slow for short/integer keys. If profiling shows hashing hot: `rustc-hash` FxHashMap (fast, no HashDoS protection; fine for glyph/atlas caches keyed by ints), `ahash`, `nohash_hasher`. Benchmark; results vary (+6% to -84%).
- Use Clippy `disallowed_types` to stop accidental std HashMap use.

## I/O / byte scanning (PB io.html, memchr docs)
- Buffer I/O (`BufWriter`, `BufRead`); lock stdout once. For raw bytes avoid `String` UTF-8 validation: use `read_until`/bytes, `bstr` (PB io.html). Terminal: read PTY into a fixed reused `[u8; 64K]` buffer [buffer size mine, [unverified]].
- `memchr`/`memchr2/3` (https://docs.rs/memchr/latest/memchr/): SIMD on x86_64 with runtime AVX2 detection under `std`; "over an order of magnitude faster" on large haystacks, marginally slower on tiny ones. Use `memchr2(0x1b, 0x07, buf)` to find ESC/BEL boundaries for OSC; `memmem::Finder` for a fixed multi-byte needle (build once, reuse). Fast-path plain printable runs between ESC/control bytes.
  ```rust
  // before: buf.iter().position(|&b| b == 0x1b)
  // after:  memchr::memchr(0x1b, buf)
  ```

## Locks and channels
- parking_lot vs std Mutex (PB standard-library-types.html): "measure before switching"; std improved greatly on some platforms (Windows std Mutex uses SRWLOCK-like futex-style primitives [unverified]). Default std Mutex; no poisoning-handling cost with parking_lot is the main ergonomic gain [unverified].
- Lock-hold-time guidance [unverified, general]: take the lock, copy/snapshot minimal data (or swap an `Arc`), release, then build text runs outside the lock. Never do I/O or channel sends while holding the grid mutex. Reader thread: parse a whole read chunk, take the lock once per chunk, not per byte.
- crossbeam-channel: "more features and better performance" than std mpsc, `select!`, bounded (README: https://github.com/crossbeam-rs/crossbeam/tree/master/crossbeam-channel). No numbers read; std mpsc being crossbeam-based since Rust 1.67 [unverified]. For a single-consumer "dirty/wake" signal prefer a bounded(1)/coalescing signal or atomic flag over unbounded per-chunk messages.
- Idle ~0% CPU: block on the PTY read / channel recv; never poll or use timers when nothing changed [general; unverified in these sources].

## Parallelism (PB parallelism.html)
- Book only points to rayon/crossbeam and says little else. Terminal needs no rayon; one reader thread + UI thread suffices.

## Benchmarking
- divan (https://github.com/nvzqz/divan): `[[bench]] name="x" harness=false`, `#[divan::bench]`, `cargo bench`, `cargo bench -- --test` in CI. `black_box`, AllocProfiler [unverified]. Criterion [unverified]; iai-callgrind needs Valgrind → not on Windows [unverified].
- Regression-test allocation counts with dhat-rs heap testing (PB heap-allocations.html).

## How to measure on Windows
```powershell
# Build with symbols (add [profile.profiling] above)
cargo build --profile profiling
# CPU sampling incl. off-CPU (lock waits) - samply README
cargo install --locked samply
samply record target\profiling\kestrel.exe        # opens Firefox Profiler; profiles in %LOCALAPPDATA%\samply\profiles
# Heap: add dhat crate + #[global_allocator] dhat::Alloc under a `dhat-heap` feature
cargo run --profile profiling --features dhat-heap  # writes dhat-heap.json -> https://nnethercote.github.io/dhatview/ [unverified URL]
# Benchmarks
cargo bench                      # divan/criterion
# Memory vs 60 MB budget (Private Working Set)
Get-Process kestrel | Select Name,@{n='PrivMB';e={$_.PrivateMemorySize64/1MB}},@{n='WSMB';e={$_.WorkingSet64/1MB}}
# Idle CPU: Task Manager Details, or
Get-Counter '\Process(kestrel)\% Processor Time' -SampleInterval 5 -MaxSamples 6
# Startup: Measure-Command only times launch; for first frame, log Instant::now() at main() and at first paint
# Deeper: Windows Performance Recorder/Analyzer (wpr -start CPU; ... wpr -stop out.etl; open in WPA) [unverified]; Superluminal, Tracy [unverified]; cargo-flamegraph on Windows uses dtrace/xperf, flaky [unverified]; VTune / AMD uProf listed by PB profiling.html
```

## Rules for Kestrel
1. Profile before optimising; keep a `profiling` profile (release + line-tables-only) and use samply (sampling, on- and off-CPU).
2. Release: `lto="fat"`, `codegen-units=1`, `panic="abort"` (if GPUI/deps allow); benchmark each; defer PGO.
3. Try mimalloc; keep it only if Private Working Set and first-frame time beat the default heap in your measurement.
4. Idle = blocked: PTY reader blocks on read, UI wakes only on a channel/notify event; no polling timers, no render when the grid is not dirty.
5. Reader thread: parse per read chunk, lock the grid once per chunk, never per byte or per escape sequence.
6. Hold the grid mutex only to copy out/mutate; no allocation-heavy work, channel sends or I/O under it.
7. Start with std Mutex; switch to parking_lot only if measured contention (PB: "measure before switching").
8. Coalesce wakeups: one dirty flag/bounded(1) signal per frame, not a message per chunk; bound channel capacity.
9. Scan the byte stream with `memchr2`/`memchr3` for ESC/BEL/control bytes and bulk-handle the printable run between; keep bytes as `&[u8]`, no `String` validation until needed.
10. Reuse buffers everywhere hot: fixed read buffer, scratch `Vec` of runs per frame, `clear()` not new, `with_capacity` otherwise.
11. Snapshot into runs by merging adjacent cells of equal style; skip unchanged rows (per-row dirty bits) so frame cost scales with changes.
12. No `format!`/`to_string` per frame or per cell; share text via `SharedString`/`Arc<str>` [GPUI API: unverified] and reuse String buffers.
13. Keep `Cell` tiny (assert size with `assert_eq_size!`), use u16/u32 indices and packed colour; consider SoA for the grid if row scans dominate [unverified].
14. Use `SmallVec` only for proven short vecs (e.g. CSI params) and benchmark it.
15. Iterate/slice rows instead of indexing in loops; `chunks_exact`, `extend`, `filter_map`; no `collect` when only iterating.
16. Avoid `dyn` and `Box` in the parser/snapshot loops; use enums/generics; `#[inline]` only on tiny hot fns and `#[cold]` on error paths; check asm for hot loops.
17. Use FxHashMap only for hot int-keyed maps (glyph/cell caches) with Clippy `disallowed_types`.
18. Add divan benches for parser throughput (MB/s), snapshot time and allocs per frame; run in CI with `-- --test`; guard allocs with dhat-rs tests.
19. Track budgets continuously: idle CPU (Get-Counter), Private Working Set <= 60 MB, first-frame timestamp <= 200 ms, frame time < 16 ms.
