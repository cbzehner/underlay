import Foundation
import Darwin
import TelemetryCore
import UnderlayRuntime

let usage = """
Usage: underlay-cli [--once | --watch | --bench] [--interval-ms N] [--count N] [--iterations N] [--json]
       underlay-cli metrics [--json]
       underlay-cli list-packs [--json]
       underlay-cli list-themes [--json]
       underlay-cli validate-pack <path|builtin:id> [--theme ID] [--all-aspects] [--json]
       underlay-cli simulate <path|builtin:id> [metric=value ...] [--mode full|compact] [--theme ID]
  --once       Sample twice and print a summary (default; interval 500 ms)
  --watch      Print each sample (default interval 2000 ms; count 0 runs forever)
  --bench      Measure synchronous sampling (default 1000 iterations)
  --json       Print output as JSON
"""
func printJSON(_ value: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}
func groupName(_ group: MetricGroup) -> String {
    var names: [String] = []
    if group.contains(.coreFast) { names.append("coreFast") }
    if group.contains(.perCore) { names.append("perCore") }
    if group.contains(.network) { names.append("network") }
    if group.contains(.processes) { names.append("processes") }
    if group.contains(.power) { names.append("power") }
    if group.contains(.storage) { names.append("storage") }
    if group.contains(.storagePurgeable) { names.append("storagePurgeable") }
    if group.contains(.aiQuotas) { names.append("aiQuotas") }
    if group.contains(.networkRoute) { names.append("networkRoute") }
    if group.contains(.codingAgents) { names.append("codingAgents") }
    if group.contains(.devPulse) { names.append("devPulse") }
    if group.contains(.devPorts) { names.append("devPorts") }
    if group.contains(.egressAtlas) { names.append("egressAtlas") }
    return names.isEmpty ? "coreFast" : names.joined(separator: ",")
}
let commandArgs = Array(CommandLine.arguments.dropFirst())
if let command = commandArgs.first, ["metrics", "list-packs", "list-themes", "validate-pack", "simulate"].contains(command) {
    let options = Array(commandArgs.dropFirst()), asJSON = options.contains("--json")
    do {
        if command == "metrics" {
            guard options.allSatisfy({ $0 == "--json" }) else { throw PackValidationError("Invalid metrics arguments") }
            let entries = MetricID.allCases.map { ["id": $0.rawValue, "kind": $0.kind.rawValue, "group": groupName($0.group), "summary": $0.summary] }
            if asJSON { try printJSON(entries) } else { for entry in entries { print("\(entry["id"]!)\t\(entry["kind"]!)\t\(entry["group"]!)\t\(entry["summary"]!)") } }
        } else if command == "list-packs" {
            guard options.allSatisfy({ $0 == "--json" }) else { throw PackValidationError("Invalid list-packs arguments") }
            let entries = BuiltInPacks.all.map { ["id": $0.id, "name": $0.name, "description": $0.description] }
            if asJSON { try printJSON(entries) } else { for pack in BuiltInPacks.all { print("\(pack.id)\t\(pack.name)\t\(pack.description)") } }
        } else if command == "list-themes" {
            guard options.allSatisfy({ $0 == "--json" }) else { throw PackValidationError("Invalid list-themes arguments") }
            let entries = PackTheme.all.map { ["id": $0.id.rawValue, "name": $0.name, "chrome": $0.chrome.rawValue, "description": $0.description] }
            if asJSON { try printJSON(entries) } else { for t in PackTheme.all { print("\(t.id.rawValue)\t\(t.name)\t\(t.chrome.rawValue)\t\(t.description)") } }
        } else if command == "simulate" {
            guard let target = options.first, !target.hasPrefix("--") else {
                throw PackValidationError("Expected simulate <path|builtin:id> [metric=value ...] [--mode full|compact] [--theme ID]")
            }
            let data: Data
            if target.hasPrefix("builtin:") {
                guard let src = BuiltInPacks.source(id: String(target.dropFirst(8))) else { throw PackValidationError("Unknown built-in pack") }
                data = Data(src.json5.utf8)
            } else {
                data = try PackCompiler.loadPackFile(at: URL(fileURLWithPath: target).standardizedFileURL)
            }
            var simMode = PackMode.full
            var simTheme: PackTheme? = nil
            var overrides: [MetricID: MetricValue] = [
                .cpuTotal: .number(0.24), .cpuUser: .number(0.18), .cpuSystem: .number(0.06),
                .cpuCoreCount: .number(16), .cpuBusyCores: .number(3.84),
                .memoryUsedFraction: .number(0.68), .memoryAppBytes: .number(21.4 * 1_073_741_824),
                .memoryWiredBytes: .number(8.6 * 1_073_741_824), .memoryCompressedBytes: .number(13.8 * 1_073_741_824),
                .memorySwapUsedBytes: .number(2.1 * 1_073_741_824), .networkRxRate: .number(420 * 1024),
                .networkTxRate: .number(115 * 1024), .networkInterface: .string("en0"),
                .hostLoad1m: .number(2.15), .hostUptimeSec: .number(185_400), .memoryPressure: .state("NORMAL"),
                .procRunawayCount: .number(0), .procWakeupsTotal: .number(184),
                .procSentinelState: .state("NOMINAL"), .procDeniedCount: .number(18),
                .powerBatteryFraction: .number(0.72), .powerBatteryHealth: .number(0.95),
                .powerCycleCount: .number(112), .powerTimeRemainingSec: .number(15_300),
                .powerWatts: .number(-14.8), .powerSystemWatts: .number(14.8), .powerAdapterWatts: .number(0),
                .powerSleepLockCount: .number(1), .powerSource: .state("BATTERY"),
                .powerChargeState: .state("DISCHARGING"), .powerThermalState: .state("NOMINAL"),
                .powerLowPowerMode: .state("OFF"),
                .diskReadRate: .number(84.2 * 1_048_576), .diskWriteRate: .number(31.5 * 1_048_576),
                .diskReadIops: .number(1_420), .diskWriteIops: .number(680), .diskIops: .number(2_100),
                .diskTotalBytes: .number(1_000 * 1_073_741_824), .diskUsedBytes: .number(570 * 1_073_741_824),
                .diskNonPurgeableUsedBytes: .number(542 * 1_073_741_824), .diskFreeBytes: .number(430 * 1_073_741_824),
                .diskPurgeableBytes: .number(28 * 1_073_741_824), .diskAvailableBytes: .number(458 * 1_073_741_824),
                .diskUsedFraction: .number(0.57), .diskFreeFraction: .number(0.43), .diskAvailableFraction: .number(0.458),
                .diskVolumeName: .string("Macintosh HD"), .diskHeadroomState: .state("NOMINAL"),
                .aiQuotaState: .state("NOMINAL"), .aiMaxUsedFraction: .number(0.72), .aiMaxPaceDelta: .number(0.18),
                .aiHotCount: .number(1), .aiProviderCount: .number(4), .aiTopProvider: .string("Claude Max"),
                .aiTodayCostUsd: .number(7.85), .aiTodayTokens: .number(4_100_000), .aiCacheHitFraction: .number(0.82),
                .aiFeedAgeSec: .number(24),
                .netLinkState: .state("ONLINE"), .netTunnelMode: .state("TUNNEL"),
                .netHardwareKind: .string("Wi-Fi"), .netVpnInterface: .string("utun4 Tailscale"),
                .netVpnCount: .number(1), .netDnsPrimary: .string("1.1.1.1"), .netDnsCount: .number(2),
                .netGateway: .string("192.168.1.1"), .netMtu: .number(1500), .netLinkSpeedMbps: .number(1000),
                .netErrorsPerSec: .number(0), .netSessionRxBytes: .number(1_450_000_000), .netSessionTxBytes: .number(280_000_000),
                .netRttMs: .number(14.2), .netJitterMs: .number(1.8), .netLossFraction: .number(0),
                .netRttTarget: .string("1.1.1.1"),
                .procAgentState: .state("ACTIVE"), .procAgentCount: .number(3), .procAgentActiveCount: .number(2),
                .procAgentWaitingCount: .number(1), .procAgentStalledCount: .number(0),
                .procAgentBusyCores: .number(1.4), .procAgentMemBytes: .number(1_280_000_000),
                .devBuildState: .state("BUILDING"), .devBuildCount: .number(4), .devBuildBusyCores: .number(2.8),
                .devContainerRuntime: .string("OrbStack"), .devContainerCount: .number(3),
                .devContainerMemBytes: .number(1_181_116_006), .devWorktreeCount: .number(4), .devDirtyWorktreeCount: .number(2),
                .netListenerState: .state("LOCAL"), .netListenerCount: .number(5),
                .netLanExposedCount: .number(0), .netListenerClients: .number(7),
                .netEgressState: .state("NOMINAL"), .netEgressFlowCount: .number(12),
                .netEgressEndpointCount: .number(6), .netEgressRegionCount: .number(3), .netEgressAnomalyCount: .number(0),
            ]
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--mode" {
                    guard i < options.count, let m = PackMode(rawValue: options[i]) else { throw PackValidationError("Invalid --mode") }
                    simMode = m; i += 1
                } else if tok == "--theme" {
                    guard i < options.count, let tid = PackThemeID.parse(options[i]) else { throw PackValidationError("Invalid --theme") }
                    simTheme = PackTheme.theme(for: tid); i += 1
                } else if tok.contains("=") {
                    let kv = tok.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2, let m = MetricID(rawValue: String(kv[0])) else { throw PackValidationError("Invalid override '\(tok)'") }
                    let v = String(kv[1])
                    if m.kind == .state { overrides[m] = .state(v.uppercased()) }
                    else if m.kind == .string { overrides[m] = .string(v) }
                    else if let num = Double(v), num.isFinite { overrides[m] = .number(num) }
                    else { throw PackValidationError("Expected numeric value for \(m.rawValue)") }
                } else {
                    throw PackValidationError("Unknown simulate option '\(tok)'")
                }
            }
            let pack = try PackCompiler.compile(data: data, theme: simTheme).get()
            let fixture = PackCompiler.standardDisplayFixtures[0]
            let plan = try PackCompiler.resolveLayout(pack: pack, mode: simMode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
            let eval = RuleEvaluator().evaluate(rules: pack.rules) { overrides[$0] ?? .unavailable }
            print("Pack \(pack.id) [\(simMode.rawValue)] panels=\(plan.panels.count)")
            for placed in plan.panels {
                let eff = eval.effectivePanel(placed.panel)
                let changed = eff != placed.panel ? " [RULE ACTIVE chrome=\(eff.chrome.rawValue)]" : ""
                print("  panel \(placed.panel.id)\(changed):")
                for pw in placed.widgets {
                    if let tmpl = pw.widget.template {
                        print("    text: \(tmpl.render { overrides[$0] ?? .unavailable })")
                    } else if pw.widget.kind == .atlas {
                        print("    atlas[\(pw.widget.bind.first?.rawValue ?? "net.egressFlows")]: world dot-matrix (\(Int(pw.rect.width))x\(Int(pw.rect.height))pt)")
                    } else if pw.widget.kind == .table, let colID = pw.widget.bind.first?.collectionID {
                        let cols = pw.widget.tableColumns ?? TableProjector.defaultColumns(for: colID, availableWidthPt: pw.rect.width)
                        let desc = cols.map { "\($0.label)(\($0.kind.rawValue))" }.joined(separator: " | ")
                        print("    table[\(colID.rawValue)]: \(desc)")
                    }
                }
            }
        } else {
            var targetPath: String? = nil
            var valTheme: PackTheme? = nil
            var allAspects = false
            var idx = 0
            while idx < options.count {
                let tok = options[idx]; idx += 1
                if tok == "--json" { continue }
                if tok == "--all-aspects" { allAspects = true; continue }
                if tok == "--theme" {
                    guard idx < options.count, let tid = PackThemeID.parse(options[idx]) else { throw PackValidationError("Invalid --theme") }
                    valTheme = PackTheme.theme(for: tid); idx += 1; continue
                }
                if tok.hasPrefix("--") || targetPath != nil {
                    throw PackValidationError("Expected validate-pack <path|builtin:id> [--theme ID] [--all-aspects] [--json]")
                }
                targetPath = tok
            }
            guard let path = targetPath else { throw PackValidationError("Expected validate-pack <path|builtin:id> [--theme ID] [--all-aspects] [--json]") }
            let data: Data
            if path.hasPrefix("builtin:") {
                guard let source = BuiltInPacks.source(id: String(path.dropFirst(8))) else { throw PackValidationError("Unknown built-in pack") }
                data = Data(source.json5.utf8)
            } else {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                data = try PackCompiler.loadPackFile(at: url)
            }
            let pack = try PackCompiler.compile(data: data, theme: valTheme).get()
            let fixtures = allAspects ? PackCompiler.standardDisplayFixtures : Array(PackCompiler.standardDisplayFixtures.prefix(1))
            var results: [[String: Any]] = []
            for fixture in fixtures { for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                results.append(["fixture": fixture.name, "mode": mode.rawValue, "warnings": plan.warnings, "expandedLayers": plan.resources.expandedLayers, "plotTexels": plan.resources.plotTexels, "shapeAreaPx": plan.resources.shapeAreaPx, "ownedRasterBytes": plan.resources.ownedRasterBytes])
            } }
            if asJSON {
                try printJSON(["id": pack.id, "results": results])
            } else {
                for r in results {
                    let warns = (r["warnings"] as? [String]) ?? []
                    let warnText = warns.isEmpty ? "ok" : "warnings: " + warns.joined(separator: "; ")
                    print("\(pack.id) [\(r["fixture"]!)/\(r["mode"]!)] layers=\(r["expandedLayers"]!) texels=\(r["plotTexels"]!) shapePx=\(r["shapeAreaPx"]!) raster=\(formatBytes(Double(r["ownedRasterBytes"] as? Int ?? 0))) (\(warnText))")
                }
            }
        }
        exit(0)
    } catch {
        if asJSON { try? printJSON(["error": error.localizedDescription]) } else { fputs("\(error.localizedDescription)\n", stderr) }
        exit(1)
    }
}
enum Mode { case once, watch, bench }
var mode = Mode.once, interval: UInt64?, count = 0, iterations = 1000, json = false
var args = Array(CommandLine.arguments.dropFirst()), index = 0
func fail(_ message: String) -> Never { fputs("\(message)\n\(usage)\n", stderr); exit(2) }
while index < args.count {
    let arg = args[index]; index += 1
    switch arg {
    case "--help": print(usage); exit(0)
    case "--once": mode = .once
    case "--watch": mode = .watch
    case "--bench": mode = .bench
    case "--json": json = true
    case "--interval-ms", "--count", "--iterations":
        guard index < args.count, let value = Int(args[index]), value >= 0 else { fail("Invalid value for \(arg)") }
        index += 1
        if arg == "--interval-ms" { guard value > 0, value <= Int(UInt32.max / 1000) else { fail("Invalid interval") }; interval = UInt64(value) }
        else if arg == "--count" { count = value }
        else { guard value > 0 else { fail("Iterations must be positive") }; iterations = value }
    default: fail("Unknown argument: \(arg)")
    }
}
let effectiveIntervalMs = interval ?? (mode == .watch ? 2000 : 500)
let cliFeedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
let cliTb = DarwinProcessProbe.timebase()
let cliGap = max(60.0, Double(effectiveIntervalMs) / 1000.0 * 2.5)
let cliProcSampler = ProcessSampler(probe: DarwinProcessProbe(), timebaseNumer: cliTb.numer, timebaseDenom: cliTb.denom, maxSampleGapSeconds: cliGap, topLimit: 16)
let engine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: cliFeedsDir), maxSampleGapSeconds: cliGap, processSampler: cliProcSampler)
func now() -> UInt64 { DarwinSystemProbe.monotonicContinuousNanoseconds() }
func pause(_ ms: UInt64) { usleep(useconds_t(ms * 1000)) }
func output(_ snapshot: TelemetrySnapshot) {
    if json {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(snapshot)
            print(String(decoding: data, as: UTF8.self))
        } catch {
            fputs("Unable to encode snapshot: \(error)\n", stderr)
            exit(1)
        }
    } else {
        let q = snapshot.quantized
        var line = "CPU \(q.cpuPercent)%  Memory \(q.memoryPercent)% (\(q.memoryPressure.label))  \(q.networkInterface) ↓\(q.rxKBPerSec) ↑\(q.txKBPerSec) KiB/s"
        if let p = snapshot.power, p.status.freshness != .unavailable {
            var bits: [String] = [p.source.label]
            if let f = p.batteryFraction { bits.append("\(Int((f * 100).rounded()))%") }
            if let w = p.batteryWatts { bits.append(formatSignedWatts(w)) }
            else if let sw = p.systemWatts { bits.append(formatWatts(sw)) }
            if let eta = p.timeRemainingSeconds { bits.append(formatDuration(eta)) }
            bits.append("Therm \(p.thermalLevel.label)")
            bits.append(p.assertionsAvailable ? "\(p.totalSleepAssertionCount) locks" : "locks n/a")
            line += "  Power \(bits.joined(separator: " "))"
        }
        if let d = snapshot.storage, d.status.freshness != .unavailable {
            var bits: [String] = []
            if d.ioAvailable && !d.isIOBaseline {
                bits.append("R \(formatRate(d.readBytesPerSec)) W \(formatRate(d.writeBytesPerSec)) (\(formatPerSec(d.totalIOPS)))")
            }
            if d.spaceAvailable {
                let purgeText = d.purgeableBytes.map { " +\(formatBytes(Double($0))) purge" } ?? ""
                let headText = d.headroom.map { " \($0.label)" } ?? ""
                bits.append("\(d.volumeName) \(formatBytes(Double(d.freeBytes))) free\(purgeText)\(headText)")
            }
            if !bits.isEmpty {
                line += "  Disk \(bits.joined(separator: " · "))"
            }
        }
        if let ai = snapshot.aiQuotas, ai.status.freshness == .live || ai.status.freshness == .stale {
            var bits: [String] = [ai.burnState.label]
            if let top = ai.topProviderName {
                if let used = ai.topProviderUsedFraction {
                    bits.append("\(top) \(Int((used * 100).rounded()))%")
                } else {
                    bits.append(top)
                }
            }
            if let cost = ai.todayCostUsd { bits.append(formatUSD(cost)) }
            line += "  AI \(bits.joined(separator: " "))"
        }
        if let nr = snapshot.networkRoute, nr.status.freshness != .unavailable {
            var bits: [String] = [nr.hardwareKind, nr.linkState.label, nr.tunnelMode.label]
            if let vpn = nr.vpnInterface { bits.append(vpn) }
            if let dns = nr.primaryDns { bits.append("DNS \(dns)") }
            if nr.linkState != .offline, nr.rttFreshness == .live, let ms = nr.rttMs { bits.append("RTT \(formatMilliseconds(ms))") }
            line += "  Route \(bits.joined(separator: " · "))"
        }
        if let ag = snapshot.codingAgents, ag.status.freshness == .live || ag.status.freshness == .stale {
            line += "  Agents \(ag.totalAgentCount) (\(ag.fleetState.label))"
        }
        if let dp = snapshot.devPulse, dp.status.freshness == .live || dp.status.freshness == .stale {
            line += "  Dev \(dp.buildState.label) (\(dp.totalBuildJobs) jobs)"
        }
        if let lp = snapshot.devPorts, lp.status.freshness == .live || lp.status.freshness == .stale {
            let trunc = lp.truncated ? " partial" : ""
            line += "  Ports \(lp.totalListenerCount) (\(lp.lanExposedCount) LAN)\(trunc)"
        }
        if let ea = snapshot.egressAtlas, ea.status.freshness == .live || ea.status.freshness == .stale {
            let trunc = ea.truncated ? " partial" : ""
            line += "  Atlas \(ea.totalFlowCount) flows (\(ea.uniqueEndpointCount) IPs, \(ea.regionCount) reg, \(ea.state.label))\(trunc)"
        }
        print(line)
    }
    fflush(stdout)
}
let cliFastCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .networkRoute]
let cliWatchCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .networkRoute, .codingAgents, .devPulse, .devPorts, .egressAtlas]
let cliFullCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .storagePurgeable, .aiQuotas, .networkRoute, .codingAgents, .devPulse, .devPorts, .egressAtlas]
switch mode {
case .once:
    _ = engine.sample(at: now(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: cliWatchCaps); pause(effectiveIntervalMs); output(engine.sample(at: now(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: cliFullCaps))
case .watch:
    _ = engine.sample(at: now(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: cliWatchCaps)
    var emitted = 0
    var lastPurgeNs: UInt64 = 0
    while count == 0 || emitted < count {
        pause(effectiveIntervalMs)
        let t = now()
        let needPurge = (lastPurgeNs == 0 || (t > lastPurgeNs && t - lastPurgeNs >= 30_000_000_000))
        if needPurge { lastPurgeNs = t }
        output(engine.sample(at: t, wallUnixSeconds: Date().timeIntervalSince1970, capabilities: needPurge ? cliFullCaps : cliWatchCaps))
        emitted += 1
    }
case .bench:
    var durations = [Double](); durations.reserveCapacity(iterations)
    for _ in 0..<iterations { let start = now(); _ = engine.sample(at: start, capabilities: cliFastCaps); durations.append(Double(now() - start) / 1000) }
    durations.sort()
    let average = durations.reduce(0, +) / Double(iterations)
    print(String(format: "avg %.2f µs  p95 %.2f µs (%d samples)", average, durations[Int(ceil(Double(iterations) * 0.95)) - 1], iterations))
}
