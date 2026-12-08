# Underlay Architecture

Underlay is a native macOS (`arm64`, macOS 14+) desktop telemetry app built around three constraints: low total memory (including `WindowServer`), near-zero idle energy, and calm visual restraint.

## Core split

1. **`TelemetryCore` (pure Swift + C Darwin/Mach/IOKit):**
   - Pure, synchronous state machine driven by `sample(at:)` / `sample(at:capabilities:)` with caller-supplied monotonic timestamps.
   - Owns fixed-capacity history buffers, counter-wrap math, and rate derivation.
   - No timers, no AppKit, no UI state. A headless CLI exercises the exact same core against recorded traces, `vm_stat`, `memory_pressure`, `top -l`, and `netstat -ib`.
2. **`UnderlayRuntime` (pure Swift/Foundation):**
   - Owns power policy, canonical plain-text config (`~/.config/underlay/config` with `display.built-in`, `display.external`, `display.<UUID>`), the declarative JSON5 Pack Engine (`PackModel`, `PackCompiler`, `PackStore`, `RuleEvaluator`), and 7 built-in starter packs (`ricer`, `visor`, `arena`, `reactor`, `noir`, `deck`, `flight`).
3. **`UnderlayApp` (pure AppKit, zero SwiftUI):**
   - `NSStatusItem` + `NSMenu` (static template icon; self-impact computed lazily in `menuWillOpen`).
   - Owns scheduling (`DispatchSourceTimer` on `.utility` QoS with leeway), power/sleep/lock/Low Power Mode transitions, occlusion pausing, and display lifecycle.
   - Watches the config's parent directory so atomic editor saves work reliably; `NSMenu` edits the same file.

## Rendering & desktop integration

- **Window level:** `CGWindowLevelForKey(.desktopWindow) + 1` (above `WallpaperAgent`, strictly below Finder's `.desktopIconWindow`).
- **Behavior:** Borderless, non-activating (`canBecomeKey = false`, `canBecomeMain = false`), `ignoresMouseEvents = true`, `hasShadow = false`, `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]`.
- **Full-desktop default (`ricer:full`) & Compact overlays:** Each active display runs 1 properly layer-hosted desktop `NSWindow` sized tightly to the resolved pack's `windowBounds` (`view.layer = root` before `view.wantsLayer = true`, `allowsGroupOpacity = false`, `hasShadow = false`, `masksToBounds = false`), rendering backing-free chrome + `64×64` 9-slice templates, antialiased `1x` `CGContext`/`IOSurface` plots with Y-axis gutters, bounded radial `CAShapeLayer` arcs, single-surface labeled core matrices, and `GlyphAtlas` text/process tables. Users can pick any built-in or `~/.config/underlay/packs/` JSON5 pack in `full` or `compact` mode per display.
- **Idle discipline:** Wrap every tick commit in `CATransaction.setDisableActions(true)`. Quantize displayed values (integer CPU%, network idle floor) and skip commits when nothing visible changed.

## Metrics contract (v1)

- **CPU:** Machine busy fraction from aggregate host CPU tick deltas (`0–100%`), plus Apple Silicon P/E cluster traces where verified.
- **Memory:** Lead with macOS memory pressure (`DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` + `kern.memorystatus_vm_pressure_level`) alongside documented byte accounting using runtime `vm_kernel_page_size`.
- **Network:** 64-bit counters (`NET_RT_IFLIST2` / `if_data64`) on one named primary interface so VPN tunnels never double-count traffic.
- **Processes:** Zero-TCC `proc_listallpids` + `proc_pid_rusage(RUSAGE_INFO_V4)` scanner (`ProcessSampler`) gated by `SampleCapabilities.processes`, reporting top-K processes in percent-of-one-core (Mach timebase scaled) and `ri_phys_footprint`, plus a matched-window `otherCpuPercent` remainder covering root/`EPERM` daemons.
- **Privacy & permissions:** Zero TCC prompts, zero root helpers. Do not rely on `NSWindow.SharingType.none` as a capture guarantee; one-click **Hide** orders out all windows and stops sampling immediately.

## Build phases

1. **Phase 1 — Hardware spike (`spike/`):** Measure app `phys_footprint`, `WindowServer` delta, render latency, and 20 Hz leak slope across window geometries and renderers. Verify Finder icons, desktop widgets, Dock, Stage Manager, Mission Control, and hotplug.
2. **Phase 2 — Release pipeline first:** Ship a signed, notarized, Sparkle 2 self-updating empty `.app` and Homebrew tap, verified in a clean standard account.
3. **Phase 3 — `TelemetryCore` + CLI:** Implement and verify counters across sleep/wake, VPN switches, and sustained CPU load.
4. **Phase 4 — `UnderlayRuntime` + `UnderlayApp`:** Connect core snapshots to the winning Phase 1 renderer, canonical config, and `NSMenu`.
