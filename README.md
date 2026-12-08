# Underlay

Underlay is a native macOS (`arm64`, macOS 14+) live desktop telemetry app. It sits above the macOS wallpaper and below Finder desktop icons, showing CPU, memory pressure, and primary-interface network telemetry with low memory and battery overhead.

## Architecture

- **`TelemetryCore`** (`Sources/TelemetryCore/`): Pure synchronous state machine (`sample(at:)`) backed by Darwin/Mach/SystemConfiguration probes (`host_processor_info`, `host_statistics64` with runtime `vm_kernel_page_size`, `kern.memorystatus_vm_pressure_level`, `vm.swapusage`, and 64-bit `NET_RT_IFLIST2` on the primary interface). Zero timers, zero AppKit, zero TCC permissions.
- **`UnderlayRuntime`** (`Sources/UnderlayRuntime/`): Plain-text config parser, atomic writer, parent-directory file watcher (`~/.config/underlay/config`), and deterministic power/occlusion cadence policy.
- **`Underlay`** (`Sources/UnderlayApp/`): Pure AppKit menu-bar app (`NSStatusItem` + `NSMenu`, no SwiftUI) rendering live telemetry via double-buffered `IOSurface` glyph-atlas surfaces.
- **`underlay-cli`** (`Sources/UnderlayCLI/`): Headless CLI exercising `TelemetryCore` directly (`--once`, `--watch`, `--bench`, `--json`).
- **Phase 1 hardware spike** (`spike/`): Benchmark suite and results in [docs/phase1-benchmark.md](docs/phase1-benchmark.md).

See [docs/architecture.md](docs/architecture.md) for the full engineering contract.

## Quick start

Run the full check suite (Python spike and packaging tests, Swift Testing suites, and spike smoke build):

```sh
devenv test
```

Run the headless CLI:

```sh
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run underlay-cli --once
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift run underlay-cli --watch --json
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
interval_battery_ms = 15000
pause_on_low_power = true
hide_in_screen_capture = false
layout.built-in = horizon
layout.external = horizon
# Optional per-display override (takes precedence over built-in/external; written by menu-bar selection):
# layout.<DISPLAY-UUID> = canvas
```

## Packaging

Run `./scripts/package-release.sh --local` to build an ad-hoc signed `dist/Underlay.app`, a DMG, and a local Homebrew cask (`dist/underlay.rb`). Run `./scripts/package-release.sh --release` for Developer ID signing and notarization using the Apple release variables in `secretspec.toml`. Sparkle 2 appcast signing is not yet automated; `SPARKLE_FEED_URL` and `SPARKLE_PUBLIC_ED_KEY` populate `Info.plist` when set, and appcast signing requires `sign_update` with `SPARKLE_EDDSA_PRIVATE_KEY`.

## Domains to register

Available as of 2026-12-07 (checked via `tldx`):
- `underlay.app`
- `underlay.sh`
- `underlay.top`
- `underlay.tools`
