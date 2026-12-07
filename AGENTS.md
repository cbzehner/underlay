# Stratum (`cbzehner/stratum`)

- Brand: `cbzehner` (Linear team: `CBZ`).
- Check: `devenv test`.
- Preview mode: `none`.
- Principles & blueprint: `~/Developer/cbzehner/config/PRINCIPLES.md` and `~/Developer/cbzehner/config/docs/repo-blueprint.md`.

## Ownership & invariants

- Owns Stratum, a native macOS (`arm64`, macOS 14+) live desktop telemetry app distributed via signed/notarized `.dmg`, Sparkle 2, and Homebrew tap.
- Keep `TelemetryCore` pure and synchronous (`sample(at:)`): no timers, no AppKit, no UI state. `AppShell` owns scheduling, power policy, and windows.
- Keep `AppShell` pure AppKit (`NSStatusItem` + `NSMenu`, no SwiftUI) so resident memory stays under budget.
- Zero TCC permissions and zero privileged helpers. Never mutate global macOS defaults.
- Measure both app `phys_footprint` and `WindowServer` delta before adopting any renderer or layout change.
