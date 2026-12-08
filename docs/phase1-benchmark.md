# Phase 1 Hardware Benchmark Results

Measured across 3 attached displays on Apple Silicon macOS (`arm64`):
- Built-in Liquid Retina XDR (`3456×2234`, 2× scale)
- 2× `DELL S2725QC` (`3840×2160`, 2× scale)

Harness: `/usr/bin/python3 spike/bench.py` on an active desktop session. Because concurrent desktop activity moved `WindowServer` memory by tens of megabytes between runs, the `WindowServer` delta column below is noisy and inconclusive on its own; `vmmap` dirty backing bytes isolate Underlay's own compositor allocations.

## Steady-state comparison (3 displays; 2 s cadence unless noted)

| Mode | App `phys_footprint` (peak) | Underlay dirty backing (`vmmap`) | Observed `WS delta` (noisy) | Avg / p95 render | Notes |
| :--- | ---: | :--- | ---: | ---: | :--- |
| `shell` (empty AppKit, no SwiftUI) | 14.25 MiB (14.70) | CA `144K` | `+1.0 MB` | — | Baseline floor |
| `horizon-ca` (`520×64pt` tight window, CA) | 16.95 MiB (17.67) | CA `432K` | `+16.0 MB` | 169.1 / 458.1 µs | Lowest-footprint Horizon variant |
| `canvas-ca` (root layer with no backing store, CA) | 16.52 MiB (17.42) | CA `576K` | `+26.0 MB` | 207.2 / 506.0 µs | Lowest footprint among rendered layouts |
| `horizon-iosurface` (`520×64pt`, 2× atlas) | 19.45 MiB (19.56) | IOSurface `3168K`, CA `144K` | `+2.5 MB` | 116.4 / 224.0 µs | Fastest render, lowest 20 Hz CPU |
| `horizon-fullwin` (full-screen window, strip only) | 19.55 MiB (20.11) | — | `-5.5 MB` | 169.1 / 284.8 µs | No per-strip occlusion cutoff |
| `canvas-iosurface` (root layer with no backing store, atlas tiles) | 31.84 MiB (32.42) | IOSurface `14.3M`, CA `144K` | `-146.0 MB` | 446.0 / 608.3 µs | Under 50 MiB across 3 displays |
| `horizon-iosurface-unchanged` (500 ms cadence, quantized skip) | 18.33 MiB (18.92) | IOSurface `0K` dirty | `-25.5 MB` | 129.8 / 165.4 µs | `blits=3`, `skipUnch=55` (zero steady commits) |
| `metal-empty` (3 full-screen `CAMetalLayer`s, idle) | 150.28 MiB (239.27) | Swapchains | `-22.0 MB` | — | Disqualified |
| `canvas-fullbitmap` (full-screen `NSView.draw(_:)`) | 169.53 MiB (412.99) | Full bitmaps | `+3.0 MB` | 606.8 / 3767.9 µs | Disqualified |

## 20 Hz leak torture (45 s = 900 ticks ≈ 30 min of 2 s updates)

| Mode | Memory samples (MiB) | Slope | Steady CPU @ 20 Hz | Avg / p95 render | Blits |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `horizon-iosurface` | `20, 19, 20, 20, 20` | `+0.00 MiB` | `1.011%` (~`0.025%` @ 2 s) | 113.9 / 191.5 µs | 2518 |
| `horizon-ca` | `17, 17, 17, 17, 17` | `+0.00 MiB` | `1.238%` (~`0.031%` @ 2 s) | 181.4 / 346.1 µs | 2700 |
| `canvas-iosurface` | `31, 31, 31, 31, 31` | `+0.00 MiB` | `1.705%` (~`0.043%` @ 2 s) | 260.4 / 460.8 µs | 2480 |

## Decision

1. **Adopt the double-buffered `IOSurface` glyph-atlas renderer** for both layouts: it delivers the fastest frame time (`114 µs`), lowest steady-state CPU at 20 Hz (`1.01%`, or `~0.025%` at 2 s across 3 displays), zero memory growth, and zero steady-state dirty surfaces when quantized values do not change.
2. **Ship `Horizon` as the default layout** (`19.45 MiB` across 3 displays, `3.1 MiB` dirty `IOSurface` backing; tight window inside `visibleFrame` with per-window `occlusionState` pause).
3. **Keep `Canvas` as a provisional per-display opt-in layout** (`31.84 MiB` across 3 displays, `14.3 MiB` dirty `IOSurface` backing, `+0.00 MiB` leak slope). Final promotion from provisional requires both pending gates in [docs/architecture.md](architecture.md): an idle-desktop `WindowServer` delta check and visual legibility verification over light/dark wallpapers and desktop widgets.
4. **Reject full-screen `NSView.draw(_:)` and `CAMetalLayer`** (`150–170 MiB` resident, `239–413 MiB` peak).
5. **Open verification item:** `WindowServer` delta was noisy on an active desktop session (`-146 MB` to `+26 MB`), so `WindowServer` overhead remains to be re-measured on an idle desktop if compositor memory ever becomes suspect.
