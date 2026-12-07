# Stratum

Stratum is a native macOS (`arm64`, macOS 14+) live desktop telemetry app. It sits directly above the macOS wallpaper and below Finder desktop icons, showing calm CPU, memory, and network telemetry with minimal memory and battery use.

## Status

**Phase 1: Hardware Spike (`spike/`).** Before building the telemetry collector or release shell, we benchmark window geometry, compositor cost (`WindowServer` delta + app `phys_footprint`), rendering paths (`IOSurface` glyph atlas vs. Core Animation vs. naive `NSView.draw(_:)` vs. `CAMetalLayer`), and 20 Hz leak stability on real hardware.

See [docs/architecture.md](docs/architecture.md) for the full design and engineering contract.

## Quick start

Run the automated benchmark suite on your currently attached displays:

```sh
python3 spike/bench.py
```

Launch the interactive menu-bar preview to test layouts, desktop icons, widgets, and Dock interaction live:

```sh
env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swiftc -O -swift-version 5 \
  -framework AppKit -framework CoreGraphics -framework CoreText \
  -framework CoreVideo -framework IOSurface -framework Metal -framework QuartzCore \
  spike/DesktopSpike.swift -o spike/DesktopSpike

./spike/DesktopSpike --mode horizon-iosurface --interval-ms 2000
```

Run checks:

```sh
devenv test
```
