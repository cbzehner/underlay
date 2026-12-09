# Underlay

Underlay is a native macOS (`arm64`, macOS 14+) live desktop telemetry app. It sits above the macOS wallpaper and below Finder desktop icons, showing CPU, memory pressure, and primary-interface network telemetry with low memory and battery overhead.

## Architecture

- **`TelemetryCore`** (`Sources/TelemetryCore/`): Pure synchronous state machine (`sample(at:wallUnixSeconds:capabilities:isOnBattery:)`) backed by Darwin, Mach, SystemConfiguration, IOKit, and hardened local feed probes. It samples host CPU ticks (`host_processor_info`), memory stats (`host_statistics64` with runtime `vm_kernel_page_size`, `kern.memorystatus_vm_pressure_level`, `vm.swapusage`), 64-bit primary-interface network counters (`NET_RT_IFLIST2`), uptime (`kern.boottime`), processes (`proc_pid_rusage` with `pkgWakeupsPerSec`, per-process disk I/O, two-lane runaway detection, user-UID coding agent and build-toolchain detection via `KERN_PROCARGS2` argv-only decoding and kernel-only `PROC_PIDVNODEPATHINFO` worktree labels, and freshness/coverage status), power (`IOPSCopyPowerSourcesInfo`, `AppleSmartBattery`, `ProcessInfo.thermalState`, `IOPMCopyAssertionsByProcess`, and freshness status), storage (physical `IOBlockStorageDriver` counters, startup Data volume `statfs`, and cadenced `volumeAvailableCapacityForImportantUsage` purgeable estimates), network route/VPN/DNS (`SCDynamicStore`, `SCNetworkInterfaceCopyAll`, `getifaddrs`, and `NET_RT_IFLIST2` with zero CoreWLAN, zero reverse DNS, and zero outgoing pings), local user-UID TCP listener and public IPv4/IPv6 egress flow inspection (`PROC_PIDLISTFDS`/`PROC_PIDFDSOCKETINFO` with bundled offline CIDR GeoIP lookup and zero reverse DNS), and hardened local JSON feeds (`~/.config/underlay/feeds/ai-quotas.json`, optional `net-rtt.json`, and optional `dev-pulse.json`, enforcing owner-only `0700`-or-stricter directory mode, `O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC`, `<= 64 KiB`, owner UID, and single hardlink). Zero timers, zero AppKit, zero TCC permissions.
- **`UnderlayRuntime`** (`Sources/UnderlayRuntime/`): Plain-text config parser (`~/.config/underlay/config`), declarative JSON5 Pack Engine (`PackModel`, `PanelModules`, `PackCompiler`, `PackStore`, `RuleEvaluator`, `TelemetryProjection`), 10 built-in packs (3 dense curated cockpits: `workstation`, `netwatch`, `vitals`, plus 7 signature theme packs: `ricer`, `visor`, `arena`, `reactor`, `noir`, `deck`, `flight`), reusable panel modules (`module: 'agents' | 'aiQuotas' | ...`), `collapseWhenUnavailable` dynamic layout redistribution, aggregate multi-display raster budgets, and deterministic power/occlusion cadence policy.
- **`Underlay`** (`Sources/UnderlayApp/`): Pure AppKit menu-bar app (`NSStatusItem` + `NSMenu`, no SwiftUI) rendering compiled packs through 1 layer-hosted desktop `NSWindow` per display, backing-free `CALayer` chrome + `64×64` 9-slice templates, antialiased `1x` `CGContext`/`IOSurface` plots (including signed Watts and mirrored network/disk waveforms) with Y-axis gutters, `1x` dot-matrix world egress atlas canvases, bounded radial `CAShapeLayer` arcs, single-surface core matrices, shared `GlyphAtlas` text and typed pill-badge/meter-bar tables (`proc.sentinel`, `proc.topWakeups`, `proc.topDisk`, `proc.runaways`, `proc.topCpu`, `proc.topMem`, `power.sleepAssertions`, `ai.quotas`, `proc.agents`, `dev.builds`, `net.listeners`, `net.egressFlows`), and an optional "Needs Attention" menu section with confirmed, PID-start-time-verified `SIGTERM` actions for user-owned runaway processes.
- **`underlay-cli`** (`Sources/UnderlayCLI/`): Headless CLI for live telemetry (`--once`, `--watch`, `--bench`, `--json`) and pack authoring (`metrics`, `list-packs`, `validate-pack`, `simulate`).
- **Phase 1 hardware spike** (`spike/`): Benchmark suite and results in [docs/phase1-benchmark.md](docs/phase1-benchmark.md).

See [docs/architecture.md](docs/architecture.md) for the full engineering contract.

## Quick start

Run the full check suite (Python spike and packaging tests, Swift Testing suites, and spike smoke build):

```sh
devenv test
```

Run the headless CLI or validate/simulate packs:

```sh
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run underlay-cli --once
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run underlay-cli list-packs
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run underlay-cli validate-pack builtin:workstation --all-aspects
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run underlay-cli simulate builtin:flight cpu.total=0.92 memory.pressure=critical
```

Launch the menu-bar desktop app:

```sh
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run Underlay
```

Run the Phase 1 hardware benchmark across attached displays:

```sh
python3 spike/bench.py
```

## Configuration

Underlay selects its config path in this order: `--config <path>`, `UNDERLAY_CONFIG`, `$XDG_CONFIG_HOME/underlay/config`, then `~/.config/underlay/config`. It reloads automatically on atomic editor saves. Menu-bar changes write back to the same file using the canonical serializer (comments and unknown keys are not preserved).

```ini
interval_ac_ms = 2000
interval_battery_ms = 3000
pause_on_low_power = true
hide_in_screen_capture = false
display.built-in = ricer:full
display.external = ricer:full
# Optional per-display override (takes precedence over built-in/external; written by menu-bar selection):
# display.<DISPLAY-UUID> = visor:full
```

Custom JSON5 packs live in `~/.config/underlay/packs/` (hot-reloaded on atomic save; use **Duplicate & Edit Current Pack…** from the menu bar to clone any built-in pack). Panels can declare `module: 'agents' | 'aiQuotas' | 'devPorts' | 'devPulse' | 'egressAtlas' | 'route' | 'cpu' | 'memoryDisk' | 'power' | 'storageIo' | 'sentinel' | 'sleepLocks'` to reuse curated widgets that inherit your pack's color tokens, and optional feed panels can set `collapseWhenUnavailable: 'ai.quotaState'` so neighboring panels reclaim vertical space when a feed file is absent. Legacy `layout.*` keys (`horizon`, `canvas`, `off`) are automatically migrated on load.

Local JSON feeds (`ai-quotas.json`, optional `net-rtt.json`, and optional `dev-pulse.json`) live in `~/.config/underlay/feeds/` (or `UNDERLAY_FEEDS_DIR`). Underlay refuses to read feeds unless the directory is owner-only with zero group/other permission bits (e.g. `chmod 700`) and each feed is a non-symlink, single-link, non-group/world-writable regular file of at most 64 KiB. Producers should write to a temporary file in the same directory and `rename` it atomically.

Minimal `ai-quotas.json` schema (`schemaVersion: 1`, timestamps in Unix seconds, `ttlSeconds` 10..86400 default 300, up to 16 providers; `status` accepts `ok|degraded|exhausted|relogin|error`; elapsed pace is taken from `elapsedFraction` or derived from `windowSeconds` + `resetAt`):

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "ttlSeconds": 300,
  "todayCostUsd": 7.85,
  "todayTokens": 4100000,
  "cacheHitFraction": 0.82,
  "providers": [
    {
      "name": "Claude Max",
      "window": "5h",
      "usedFraction": 0.72,
      "windowSeconds": 18000,
      "weeklyUsedFraction": 0.38,
      "resetAt": 1765248400,
      "status": "ok"
    }
  ]
}
```

Minimal optional `net-rtt.json` schema (`schemaVersion: 1`, `generatedAt` in Unix seconds, `rttMs` in `0..60000`, optional `ttlSeconds` `5..86400` default `60`, `jitterMs`, `lossFraction` `0..1`, `target`):

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "ttlSeconds": 60,
  "target": "1.1.1.1",
  "rttMs": 14.2,
  "jitterMs": 1.8,
  "lossFraction": 0.0
}
```

Minimal optional `dev-pulse.json` schema (`schemaVersion: 1`, `generatedAt` in Unix seconds, optional `ttlSeconds` `10..86400` default `120`, `containerRuntime`, `runningContainers`, `containerMemBytes`, `worktreeCount`, `dirtyWorktreeCount`):

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "ttlSeconds": 120,
  "containerRuntime": "OrbStack",
  "runningContainers": 3,
  "containerMemBytes": 1181116006,
  "worktreeCount": 4,
  "dirtyWorktreeCount": 2
}
```

## Packaging

Run `./scripts/package-release.sh --local` to build an ad-hoc signed `dist/Underlay.app`, a DMG, and a local Homebrew cask (`dist/underlay.rb`). Run `./scripts/package-release.sh --release` for Developer ID signing and notarization using the Apple release variables in `secretspec.toml`. Sparkle 2 appcast signing is not yet automated; `SPARKLE_FEED_URL` and `SPARKLE_PUBLIC_ED_KEY` populate `Info.plist` when set, and appcast signing requires `sign_update` with `SPARKLE_EDDSA_PRIVATE_KEY`.

## Domains to register

Available as of 2026-12-07 (checked via `tldx`):
- `underlay.app`
- `underlay.sh`
- `underlay.top`
- `underlay.tools`
