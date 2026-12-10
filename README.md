# Underlay

Underlay is a native macOS (`arm64`, macOS 14+) desktop telemetry overlay. It sits above your wallpaper and below Finder desktop icons, showing live system, network, dev, and coding-agent metrics without hogging memory or battery.

It is written in pure Swift and AppKit (no SwiftUI, no Electron, no root helper, and zero TCC permission prompts). Resident memory stays under ~20 MiB in single-display use (see [docs/phase1-benchmark.md](docs/phase1-benchmark.md) for 3-display prototype measurements), and sampling pauses automatically when windows cover the desktop, when the screen locks, or when Low Power Mode turns on.

![Workstation view with Terminal theme](docs/screenshots/workstation-terminal.png)

## Views and themes

Underlay separates **what data you see** (views) from **how it looks** (themes). Pick any view per display, then switch themes from the menu bar without changing your layout.

**Built-in views:**

- **Workstation** (default) - Coding agents, auto-collapsing AI quotas, local dev ports, egress geo atlas, link/VPN route, CPU, memory and APFS space, runaway sentinel, and active build pulse.
- **NetWatch** - Full-height egress geo atlas, link/VPN/DNS route, local dev ports, and runaway sentinel.
- **System Vitals** - CPU and per-core matrix, memory and APFS space, signed battery/system Watts and thermals, NVMe I/O, runaway sentinel, and active sleep locks.
- **Overview** - Clean 4-panel essentials: CPU, memory and APFS, link and network I/O, and runaway sentinel.

**Built-in themes:**

Each theme changes panel framing, typography, plot marks, core gauges, status pills, quota meters, and egress atlas rendering: `Terminal`, `Blade Runner`, `Quake`, `Spartan Visor`, `Arc Reactor`, `Noir CRT`, `LCARS Deck`, and `Flight Deck`.

| LCARS Deck (Workstation) | Arc Reactor (Workstation) |
| --- | --- |
| ![LCARS Deck theme](docs/screenshots/workstation-deck.png) | ![Arc Reactor theme](docs/screenshots/workstation-reactor.png) |

| Blade Runner (Workstation) | Quake (Workstation) |
| --- | --- |
| ![Blade Runner theme](docs/screenshots/workstation-bladerunner.png) | ![Quake theme](docs/screenshots/workstation-quake.png) |

| Noir CRT (Workstation) | Spartan Visor (NetWatch) |
| --- | --- |
| ![Noir CRT theme](docs/screenshots/workstation-noir.png) | ![Spartan Visor theme](docs/screenshots/netwatch-spartan.png) |

| Flight Deck (System Vitals) | Terminal (Overview) |
| --- | --- |
| ![Flight Deck theme](docs/screenshots/vitals-flight.png) | ![Overview view](docs/screenshots/overview-terminal.png) |

Every view also includes a **Compact** strip mode (small corner bar) and adapts to portrait displays.

## What it monitors (zero TCC, zero root)

- **CPU and memory:** Host CPU ticks, Apple Silicon P/E cluster traces, per-core bars, macOS memory pressure (`kern.memorystatus_vm_pressure_level`), and swap usage.
- **Processes and runaway sentinel:** `proc_pid_rusage` scanning with CPU, memory, idle wakeups/s, per-process disk I/O, and runaway/orphan flagging. Includes optional confirmed `SIGTERM` actions in the menu bar for your own processes.
- **Coding agents and builds:** Detects running `claude`, `codex`, `agy`, `pi`, `opencode`, `aider`, `cursor-agent`, and local compilers (`swift-frontend`, `cargo`, `tsc`, `vite`, etc.) using bounded `KERN_PROCARGS2` argv decoding (never reading `envp`) and kernel-cached `cwd` labels. Optional Claude Code and Codex hooks feed exact `APPROVAL`, `INPUT`, `TOOL`, and `ERROR` states into `agent-events.json` so blocked agents surface immediately in the attention spine and HUD Peek.
- **Local dev ports and egress atlas:** Lists your listening TCP ports (flagging wildcard/LAN binds first) and maps active public egress flows onto an offline dot-matrix world map using a bundled CIDR table. Zero reverse DNS, zero outgoing pings.
- **Power, thermals, and storage:** Signed battery/system Watts from `AppleSmartBattery`, `ProcessInfo.thermalState`, active sleep assertions, physical NVMe throughput/IOPS, and APFS free vs. purgeable headroom.
- **Optional local JSON feeds:** Reads `~/.config/underlay/feeds/` for coding-agent hook events (`agent-events.json`), AI quotas (`ai-quotas.json`), RTT (`net-rtt.json`), and container/worktree counts (`dev-pulse.json`). Underlay writes `~/.config/underlay/demand.json` so optional companion collectors (like `scripts/underlay-feeds.py`) only collect feeds your active displays use. If `ai-quotas.json` is missing, the AI Quotas panel collapses automatically and neighboring panels reclaim the space.
- **HUD Peek and Rewind:** Hold `⌃⌥U` (configurable via `peek_hotkey`) to glance at a floating overlay over any regular or fullscreen app without stealing focus. Tap `⌃⌥U` (or click **Peek HUD** in the menu bar) to latch the overlay open, navigate rows and panels with arrow keys or the pointer, inspect active highlight provenance, run safe zero-TCC actions (copy PID or command, open `localhost` dev ports, reveal binaries in Finder, or confirm `SIGTERM`), and press `[` / `]` to rewind through recent `EventJournal` bookmarks.

## Build and run

Requires Apple Silicon macOS 14+ and Swift (Xcode Command Line Tools).

Run the desktop app directly:

```sh
swift run Underlay
```

Build a local ad-hoc signed `.app` bundle in `dist/Underlay.app`:

```sh
./scripts/package-release.sh --local --no-dmg
open dist/Underlay.app
```

Use the headless CLI to inspect telemetry or validate custom packs:

```sh
swift run underlay-cli --once
swift run underlay-cli list-packs
swift run underlay-cli list-themes
swift run underlay-cli validate-pack builtin:workstation --theme bladerunner --all-aspects
swift run underlay-cli simulate builtin:workstation --theme quake cpu.total=0.92 memory.pressure=critical
swift run underlay-cli replay <trace.ndjson> --hitmap
swift run underlay-cli agent install claude
swift run underlay-cli agent install codex
```

Run the test suite (via `devenv` if installed, or `swift test` directly):

```sh
devenv test
```

## Configuration

Underlay reads `~/.config/underlay/config` (or `--config <path>`, `UNDERLAY_CONFIG`, `$XDG_CONFIG_HOME/underlay/config`) and reloads on atomic saves. Menu-bar changes rewrite the same file without preserving comments.

```ini
interval_ac_ms = 2000
interval_battery_ms = 3000
pause_on_low_power = true
hide_in_screen_capture = false
quiet_mode = true
peek_hotkey = ctrl+opt+u
menubar_format = off
ai_quotas_display = used
theme = terminal
# Appearance-adaptive or per-display themes:
# theme = light:flight,dark:noir
# theme.built-in = bladerunner
# theme.<DISPLAY-UUID> = gruvbox-warm
display.built-in = workstation:full
display.external = workstation:full
# Optional per-display override (written by menu-bar selection):
# display.<DISPLAY-UUID> = netwatch:full
```

Set `quiet_mode = false` (or toggle **Settings -> Calm Mode (Dim Nominal Panels)**) to render nominal panels at full theme contrast. Underlay bypasses Calm Mode automatically when macOS Increase Contrast is enabled.

Set `peek_hotkey = off` to disable the global Peek shortcut, or bind any modifier combination such as `opt+shift+space` or `cmd+shift+u`. Underlay uses Carbon `RegisterEventHotKey` for this shortcut and requires no Accessibility or Input Monitoring permissions.

Set `menubar_format` (or pick a preset under **Settings -> Menu Bar Telemetry**) to show fixed-width monospaced telemetry next to the menu-bar icon while active (for example `menubar_format = CPU {cpu.total:pct0} MEM {memory.usedFraction:pct0}`). Every value renders at a fixed character width so adjacent menu-bar icons never shift between active ticks, and the text clears to icon-only while Underlay is paused.

Run `underlay-cli calibrate` for a one-shot local check of your active display raster budgets, theme WCAG contrast, feed directory permissions, and recommended polling intervals. Toggle **Settings -> Launch at Login** when running from `Underlay.app` (uses native `SMAppService.mainApp` with zero TCC prompts or background helpers).

Set `ai_quotas_display = remaining` (or toggle **Settings -> Show AI Quotas as Remaining (% Left)** in the menu bar) to flip the AI Quotas table between `% Used` and `% Left`.

### Custom views (JSON5 packs) and themes

Drop `.json5` view packs into `~/.config/underlay/packs/` or click **Customize -> Duplicate & Edit Current View...** in the menu bar. Underlay hot-reloads on save and keeps the last known good pack if an edit fails validation.

Panels can reuse built-in modules (`agents`, `aiQuotas`, `devPorts`, `devPulse`, `egressAtlas`, `route`, `cpu`, `memoryDisk`, `power`, `storageIo`, `sentinel`, `sleepLocks`). Layout regions accept either explicit `cells` coordinates or CSS Grid-style ASCII `areas` strings (with `.` for empty cells):

```json5
areas: [
  "agents  atlas  cpu",
  "quotas  atlas  mem",
]
```

Press `G` inside a latched Peek HUD to toggle the layout debug overlay (panel IDs, bounds, chrome insets, and per-panel raster footprint).

Drop custom JSON5 themes into `~/.config/underlay/themes/` (`schemaVersion: 1`, optional `extends` from any built-in theme, custom `tokens`, `chrome`, `cornerRadius`, and `style` marks) and check WCAG legibility across dark and mid wallpapers before loading:

```sh
underlay-cli theme lint --all
underlay-cli theme lint ~/.config/underlay/themes/my-theme.json5
```

### Optional local feeds

Underlay never stores API keys or makes network requests. To populate optional panels, write JSON files atomically (temp file in the same directory, then `rename`) into `~/.config/underlay/feeds/` (or `UNDERLAY_FEEDS_DIR`).

Underlay writes `~/.config/underlay/demand.json` (`0600`) whenever active displays or pause state change. Run the optional companion script to refresh `dev-pulse.json` and `net-rtt.json` only when an active display demands them:

```sh
./scripts/underlay-feeds.py --once --repos-dir ~/Developer
```

Underlay enforces strict file checks before reading any feed:
- Feeds directory must be owner-only (`chmod 700`) and not a symlink.
- Each feed file must be a non-group/world-writable regular file (for example `chmod 600`), owned by you, single hardlink, non-symlink, and at most 64 KiB.

**`agent-events.json`** (`schemaVersion: 1`, up to 32 sessions, written atomically by `underlay-cli agent-event`):

Preview or install Claude Code hooks non-destructively (dry-run by default; add `--apply` to write `~/.claude/settings.json`). Claude Code reports `PermissionRequest` before approval and clears it on `PostToolUse`, `Stop`, or `SessionEnd`:

```sh
underlay-cli agent install claude
underlay-cli agent install claude --apply
underlay-cli agent install codex
```

Emit an event from a custom hook or wrapper:

```sh
underlay-cli agent-event --agent claude --session work-1 --state waiting_approval --tool Bash --worktree "$PWD"
```

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "sessions": [
    {
      "sessionId": "work-1",
      "agent": "claude",
      "pid": 41234,
      "worktree": "/Users/you/work/repo",
      "state": "waiting_approval",
      "toolName": "Bash",
      "summary": "Approve Bash",
      "updatedAt": 1765240000,
      "ttlSeconds": 600
    }
  ]
}
```

**`ai-quotas.json`** (`schemaVersion: 1`, `ttlSeconds` 10..86400, up to 16 providers):

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "ttlSeconds": 900,
  "todayCostUsd": 3.42,
  "todayTokens": 4600000,
  "cacheHitFraction": 0.94,
  "providers": [
    {
      "id": "claude-work",
      "name": "Claude* studio",
      "window": "5h",
      "usedFraction": 0.28,
      "windowSeconds": 18000,
      "weeklyUsedFraction": 0.34,
      "resetAt": 1765248400,
      "status": "ok"
    }
  ]
}
```

**`net-rtt.json`** (optional ping/jitter/loss for Link & Route):

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "ttlSeconds": 60,
  "target": "1.1.1.1",
  "rttMs": 12.4,
  "jitterMs": 1.6,
  "lossFraction": 0.0
}
```

**`dev-pulse.json`** (optional container and git worktree counts):

```json
{
  "schemaVersion": 1,
  "generatedAt": 1765240000,
  "ttlSeconds": 120,
  "containerRuntime": "OrbStack",
  "runningContainers": 3,
  "containerMemBytes": 1180000000,
  "worktreeCount": 4,
  "dirtyWorktreeCount": 1
}
```

## Architecture and limits

- **`TelemetryCore`** (`Sources/TelemetryCore/`): Pure synchronous sampling state machine backed by Darwin, Mach, IOKit, and SystemConfiguration. No timers, no AppKit, no UI state.
- **`UnderlayRuntime`** (`Sources/UnderlayRuntime/`): Config, JSON5 pack compiler, theme overrides, rule evaluator, table projector, and power/cadence policy.
- **`Underlay`** (`Sources/UnderlayApp/`): Pure AppKit menu-bar app using layer-hosted desktop windows, `IOSurface` double-buffered `CGContext` plots, and a shared `GlyphAtlas`.
- **`underlay-cli`** (`Sources/UnderlayCLI/`): Headless CLI for sampling, benchmarks, and pack validation.

See [docs/architecture.md](docs/architecture.md) and [docs/phase1-benchmark.md](docs/phase1-benchmark.md) for the memory budgets and Phase 1 hardware benchmarks.

Real limits worth knowing up front:
- Apple Silicon (`arm64`) and macOS 14+ only.
- **Exclude from Screen Capture** uses `NSWindow.SharingType.none`, which is best-effort on macOS. Use **Hide Underlay** (`⌘H`) if you need desktop panels completely gone during a screen share.
- Signed/notarized `.dmg` and Homebrew cask packaging scripts live in `scripts/package-release.sh` and `packaging/`; local builds are ad-hoc signed.

## License

[MIT](LICENSE)
