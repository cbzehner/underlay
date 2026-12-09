# Underlay Architecture

Underlay is a native macOS (`arm64`, macOS 14+) desktop telemetry app built around three constraints: low total memory (including `WindowServer`), near-zero idle energy, and calm visual restraint.

## Core split

1. **`TelemetryCore` (pure Swift + C Darwin/Mach/IOKit):**
   - Pure, synchronous state machine driven by `sample(at:)` / `sample(at:wallUnixSeconds:capabilities:isOnBattery:)` with caller-supplied monotonic and optional wall timestamps.
   - Owns fixed-capacity history buffers, counter-wrap math, rate derivation, and domain freshness/coverage status (`SampleFreshness`, `SampleCoverage`, `DomainStatus`).
   - No timers, no AppKit, no UI state. A headless CLI exercises the exact same core against recorded traces, `vm_stat`, `memory_pressure`, `top -l`, and `netstat -ib`.
2. **`UnderlayRuntime` (pure Swift, depends on `TelemetryCore`):**
   - Owns power policy, canonical plain-text config (`~/.config/underlay/config` with `display.built-in`, `display.external`, `display.<UUID>`), the declarative JSON5 Pack Engine (`PackModel`, `PackCompiler`, `PackStore`, `RuleEvaluator`, `TelemetryProjection`), and 11 built-in starter packs (`ricer`, `visor`, `arena`, `reactor`, `noir`, `deck`, `flight`, `sentinel`, `steward`, `forge`, `quota`).
   - Compiles additive `schemaVersion: 1` packs with typed `table` columns (`text`, tone `pill` badges, and pace-tick `meter` bars), `perSec`/`watts`/`signedWatts`/`duration`/`usd`/`count`/`signedPct0` formatting, signed/mirrored Watts traces, and sample-tick-decoupled rule holds (`evaluate(rules:sampleMonotonicNs:resolve:)`).
3. **`UnderlayApp` (pure AppKit, zero SwiftUI):**
   - `NSStatusItem` + `NSMenu` (static template icon; self-impact computed lazily in `menuWillOpen`).
   - Owns scheduling (`DispatchSourceTimer` on `.utility` QoS with leeway), power/sleep/lock/Low Power Mode transitions, occlusion pausing, and display lifecycle.
   - Watches the config's parent directory so atomic editor saves work reliably; `NSMenu` edits the same file.

## Rendering & desktop integration

- **Window level:** `CGWindowLevelForKey(.desktopWindow) + 1` (above `WallpaperAgent`, strictly below Finder's `.desktopIconWindow`).
- **Behavior:** Borderless, non-activating (`canBecomeKey = false`, `canBecomeMain = false`), `ignoresMouseEvents = true`, `hasShadow = false`, `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]`.
- **Full-desktop default (`ricer:full`) & Compact overlays:** Each active display runs 1 properly layer-hosted desktop `NSWindow` sized tightly to the resolved pack's `windowBounds` (`view.layer = root` before `view.wantsLayer = true`, `allowsGroupOpacity = false`, `hasShadow = false`, `masksToBounds = false`), rendering backing-free chrome + `64×64` 9-slice templates, antialiased `1x` `CGContext`/`IOSurface` plots with Y-axis gutters, bounded radial `CAShapeLayer` arcs, single-surface labeled core matrices, and `GlyphAtlas` text and typed pill-badge tables. Users can pick any built-in or `~/.config/underlay/packs/` JSON5 pack in `full` or `compact` mode per display.
- **Aggregate multi-display raster budget:** `PackCompiler` enforces per-display caps (24 MiB owned raster bytes, 1500 layers) and an aggregate cap across all active displays (48 MiB owned raster bytes, 3000 layers). If adding a display would exceed the aggregate cap, `AppController` downgrades that display to `compact` mode before allocating surfaces, or skips it if the budget is exhausted.
- **Idle discipline:** Wrap every tick commit in `CATransaction.setDisableActions(true)`. Quantize displayed values (integer CPU%, network idle floor), decouple `RuleEvaluator.holdTicks` from forced repaints, and skip commits when nothing visible changed.

## Metrics contract (v1)

- **CPU:** Machine busy fraction from aggregate host CPU tick deltas (`0–100%`), plus Apple Silicon P/E cluster traces where verified.
- **Memory:** Lead with macOS memory pressure (`DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` + `kern.memorystatus_vm_pressure_level`) alongside documented byte accounting using runtime `vm_kernel_page_size`.
- **Network:** 64-bit counters (`NET_RT_IFLIST2` / `if_data64`) on one named primary interface so VPN tunnels never double-count traffic.
- **Processes:** Zero-TCC `proc_listallpids` + `proc_pid_rusage(RUSAGE_INFO_V4)` scanner (`ProcessSampler`) gated by `SampleCapabilities.processes`, reporting full-scan top-K tables (`proc.topCpu`, `proc.topMem`, `proc.topWakeups`, `proc.topDisk`, `proc.runaways`, `proc.sentinel`), scalar/state metrics (`proc.runawayCount`, `proc.wakeupsTotal`, `proc.sentinelState`, `proc.deniedCount`), percent-of-one-core CPU (Mach timebase scaled), `ri_phys_footprint`, `ri_pkg_idle_wkups` rates, process-attributed `ri_diskio_bytesread`/`ri_diskio_byteswritten` rates, a matched-window `otherCpuPercent` remainder covering root/`EPERM` daemons, and explicit `SampleFreshness` (`live`, `baseline`, `stale`, `unavailable`, `permissionDenied`).
- **Power, Thermal & Sleep Assertions:** Zero-TCC `IOPSCopyPowerSourcesInfo` + `IOKit` `AppleSmartBattery` (`PowerTelemetryData` signed battery Watts, system load Watts, adapter Watts, battery health & cycle count, smoothed ETA) + `ProcessInfo.thermalState` + `IOPMCopyAssertionsByProcess` probe (`PowerProbe`) gated by `SampleCapabilities.power`, exposing scalar/state metrics (`power.watts`, `power.systemWatts`, `power.adapterWatts`, `power.batteryFraction`, `power.batteryHealth`, `power.cycleCount`, `power.timeRemainingSec`, `power.source`, `power.chargeState`, `power.thermalState`, `power.lowPowerMode`, `power.sleepLockCount`), signed/system Watts series (`power.wattsHistory`, `power.systemWattsHistory`), and active sleep-blocking assertion rows (`power.sleepAssertions`).
- **Storage & APFS Space:** Zero-TCC physical `IOBlockStorageDriver` probe (filtering out virtual/file-backed disk images and tracking per-`IORegistryEntryID` monotonic deltas) + startup Data volume `statfs` (`StorageProbe`) gated by `SampleCapabilities.storage`, plus cadenced Foundation `volumeAvailableCapacityForImportantUsage` purgeable estimates gated by `SampleCapabilities.storagePurgeable`. Exposes throughput/IOPS scalars and mirrored series (`disk.readRate`, `disk.writeRate`, `disk.readIops`, `disk.writeIops`, `disk.iops`, `disk.readHistory`, `disk.writeHistory`), container-wide capacity and caller-free space (`disk.totalBytes`, `disk.usedBytes`, `disk.nonPurgeableUsedBytes`, `disk.freeBytes`, `disk.purgeableBytes`, `disk.availableBytes`, `disk.usedFraction`, `disk.freeFraction`, `disk.availableFraction`, `disk.volumeName`, `disk.segments`), and AND-capped strict-free headroom alerts with exit hysteresis (`disk.headroomState`).
- **AI Quotas & Burn Pace:** Zero-TCC, zero-credential local JSON feed reader (`HardenedFeedReader` + `AIQuotaProbe`) gated by `SampleCapabilities.aiQuotas`, reading `~/.config/underlay/feeds/ai-quotas.json` (or `UNDERLAY_FEEDS_DIR`) via `O_DIRECTORY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC` + `openat(..., O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)` with owner-only directory permissions (no group/other bits, e.g. `0700`), owner UID match, `S_ISREG`, `st_nlink == 1`, non-group/world-writable mode, and a 64 KiB cap. Exposes provider quota meters with elapsed-window pace ticks and optional 7d sub-bars (`ai.quotas`), burn-pace alerts (`ai.quotaState`), peak usage/pace scalars (`ai.maxUsedFraction`, `ai.maxPaceDelta`, `ai.hotCount`, `ai.providerCount`, `ai.topProvider`), and spend/token/cache/age scalars (`ai.todayCostUsd`, `ai.todayTokens`, `ai.cacheHitFraction`, `ai.feedAgeSec`).
- **Privacy & permissions:** Zero TCC prompts, zero root helpers. Do not rely on `NSWindow.SharingType.none` as a capture guarantee; one-click **Hide** orders out all windows and stops sampling immediately.

## Build phases

1. **Phase 1 — Hardware spike (`spike/`):** Measure app `phys_footprint`, `WindowServer` delta, render latency, and 20 Hz leak slope across window geometries and renderers. Verify Finder icons, desktop widgets, Dock, Stage Manager, Mission Control, and hotplug.
2. **Phase 2 — Release pipeline first:** Ship a signed, notarized, Sparkle 2 self-updating empty `.app` and Homebrew tap, verified in a clean standard account.
3. **Phase 3 — `TelemetryCore` + CLI:** Implement and verify counters across sleep/wake, VPN switches, and sustained CPU load.
4. **Phase 4 — `UnderlayRuntime` + `UnderlayApp`:** Connect core snapshots to the winning Phase 1 renderer, canonical config, and `NSMenu`.
