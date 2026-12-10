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
       underlay-cli record <path|-> [--interval-ms N] [--count N] [--duration-s N]
       underlay-cli replay <trace.ndjson> [--pack <path|builtin:id>] [--theme ID] [--mode full|compact] [--hitmap] [--json]
       underlay-cli bench [--trace <trace.ndjson>] [--pack <path|builtin:id>] [--theme ID] [--mode full|compact] [--iterations N] [--json]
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
if let command = commandArgs.first, ["metrics", "list-packs", "list-themes", "validate-pack", "simulate", "record", "replay", "bench"].contains(command) {
    let options = Array(commandArgs.dropFirst()), asJSON = options.contains("--json")
    do {
        if command == "record" {
            guard let target = options.first, !target.hasPrefix("--") || target == "-" else {
                throw PackValidationError("Expected record <path|-> [--interval-ms N] [--count N] [--duration-s N]")
            }
            var recIntervalMs: UInt64 = 1000
            var recCount: Int? = nil
            var recDurationSec: Double? = nil
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                let val = options[i]; i += 1
                switch tok {
                case "--interval-ms":
                    guard let n = Int(val), n >= 100, n <= Int(UInt32.max / 1000) else { throw PackValidationError("Invalid --interval-ms (100..\(UInt32.max / 1000))") }
                    recIntervalMs = UInt64(n)
                case "--count":
                    guard let n = Int(val), n > 0, n <= TelemetryTraceCodec.maxRecordCount else { throw PackValidationError("Invalid --count (1..\(TelemetryTraceCodec.maxRecordCount))") }
                    recCount = n
                case "--duration-s":
                    guard let d = Double(val), d.isFinite, d > 0, d <= 86_400 else {
                        throw PackValidationError("Invalid --duration-s (0..86400)")
                    }
                    recDurationSec = d
                default:
                    throw PackValidationError("Unknown record option '\(tok)'")
                }
            }
            let effectiveCount = recCount ?? (recDurationSec == nil ? 10 : TelemetryTraceCodec.maxRecordCount)
            let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
            let tb = DarwinProcessProbe.timebase()
            let gap = max(60.0, Double(recIntervalMs) / 1000.0 * 2.5)
            let procSampler = ProcessSampler(probe: DarwinProcessProbe(), timebaseNumer: tb.numer, timebaseDenom: tb.denom, maxSampleGapSeconds: gap, topLimit: 16)
            let recEngine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: feedsDir), maxSampleGapSeconds: gap, processSampler: procSampler)
            let recCaps: SampleCapabilities = [.coreFast, .perCore, .network, .processes, .power, .storage, .aiQuotas, .networkRoute, .codingAgents, .devPulse, .devPorts, .egressAtlas]
            let recFullCaps: SampleCapabilities = recCaps.union([.storagePurgeable])

            // Warm baseline so recorded snapshots carry real deltas immediately.
            _ = recEngine.sample(at: DarwinSystemProbe.monotonicContinuousNanoseconds(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: recCaps)
            // Stream line-by-line to a 0600 temp file (O(1) memory, atomic rename on completion)
            // or directly to stdout for `-`.
            let startedNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
            let deadlineNs: UInt64? = recDurationSec.map { startedNs &+ UInt64(($0 * 1e9).rounded()) }
            var outURL: URL? = nil
            var tmpURL: URL? = nil
            var outFD: Int32 = -1
            if target != "-" {
                let resolved = URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
                let dir = resolved.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let temp = dir.appendingPathComponent(".underlay-trace-\(UUID().uuidString).tmp")
                let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                guard fd >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                outURL = resolved
                tmpURL = temp
                outFD = fd
            }
            defer {
                if outFD >= 0 { close(outFD) }
                if let tmpURL { try? FileManager.default.removeItem(at: tmpURL) }
            }
            func writeAll(_ data: Data, to fd: Int32) throws {
                try data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var written = 0
                    while written < raw.count {
                        let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                        if n < 0 {
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        written += n
                    }
                }
            }
            var recordedCount = 0
            var lastPurgeNs: UInt64 = 0
            for idx in 0..<effectiveCount {
                let waitMs: UInt64 = (idx == 0) ? min(recIntervalMs, 400) : recIntervalMs
                let nowBeforeSleep = DarwinSystemProbe.monotonicContinuousNanoseconds()
                if let deadline = deadlineNs {
                    if idx > 0 {
                        if nowBeforeSleep >= deadline { break }
                        let remainingNs = deadline - nowBeforeSleep
                        if waitMs &* 1_000_000 > remainingNs { break }
                    } else if nowBeforeSleep < deadline {
                        let remainingMs = (deadline - nowBeforeSleep) / 1_000_000
                        let cappedWaitMs = min(waitMs, remainingMs)
                        if cappedWaitMs > 0 { usleep(useconds_t(cappedWaitMs * 1000)) }
                    }
                } else {
                    usleep(useconds_t(waitMs * 1000))
                }
                if deadlineNs != nil && idx > 0 {
                    usleep(useconds_t(waitMs * 1000))
                }
                let t = DarwinSystemProbe.monotonicContinuousNanoseconds()
                let needPurge = (lastPurgeNs == 0 || (t > lastPurgeNs && t - lastPurgeNs >= 30_000_000_000))
                if needPurge { lastPurgeNs = t }
                let snap = recEngine.sample(at: t, wallUnixSeconds: Date().timeIntervalSince1970, capabilities: needPurge ? recFullCaps : recCaps)
                let line = try TelemetryTraceCodec.encodeLine(snap)
                if target == "-" {
                    print(line)
                    fflush(stdout)
                } else {
                    try writeAll(Data((line + "\n").utf8), to: outFD)
                }
                recordedCount += 1
            }
            if let outURL, let tmpPath = tmpURL?.path {
                guard recordedCount > 0 else {
                    throw TelemetryTraceError("Trace contains no snapshot records")
                }
                close(outFD)
                outFD = -1
                guard rename(tmpPath, outURL.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                tmpURL = nil
                fputs("Recorded \(recordedCount) samples to \(outURL.path)\n", stderr)
            }
        } else if command == "replay" {
            guard let tracePath = options.first, !tracePath.hasPrefix("--") else {
                throw PackValidationError("Expected replay <trace.ndjson> [--pack <path|builtin:id>] [--theme ID] [--mode full|compact] [--hitmap] [--json]")
            }
            var packTarget = "builtin:\(BuiltInPacks.defaultID)"
            var theme: PackTheme? = nil
            var replayMode = PackMode.full
            var showHitMap = false
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--json" { continue }
                if tok == "--hitmap" { showHitMap = true; continue }
                guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                let val = options[i]; i += 1
                switch tok {
                case "--pack": packTarget = val
                case "--theme":
                    guard let tid = PackThemeID.parse(val) else { throw PackValidationError("Invalid --theme '\(val)'") }
                    theme = PackTheme.theme(for: tid)
                case "--mode":
                    guard let m = PackMode(rawValue: val.lowercased()) else { throw PackValidationError("Invalid --mode '\(val)'") }
                    replayMode = m
                default:
                    throw PackValidationError("Unknown replay option '\(tok)'")
                }
            }
            let traceURL = URL(fileURLWithPath: (tracePath as NSString).expandingTildeInPath)
            let snapshots = try TelemetryTraceCodec.loadNDJSON(from: traceURL)
            let pack = try PackCompiler.compileTarget(packTarget, theme: theme)
            let fixture = PackCompiler.standardDisplayFixtures[0]
            let result = try TelemetryTraceReplayer.evaluate(
                snapshots: snapshots,
                pack: pack,
                mode: replayMode,
                displaySize: fixture.size,
                visibleRect: fixture.visibleRect,
                backingScale: fixture.backingScale
            )
            if asJSON {
                let transitions: [[String: Any]] = result.ruleTransitions.map {
                    ["frameIndex": $0.frameIndex, "monotonicNs": $0.monotonicNs, "panel": $0.panelID, "chrome": $0.chrome.rawValue, "entered": $0.entered]
                }
                let lastSnap = snapshots.last
                let provenance: [[String: Any]] = result.finalProvenance.map { p in
                    [
                        "panel": p.panelID ?? "global",
                        "metric": p.metric.rawValue,
                        "level": p.attentionLevel.shortKey,
                        "consecutiveSamples": p.consecutiveSamples,
                        "onsetObservedAfterResume": p.onsetObservedAfterResume,
                        "explanation": p.explanation(nowMonotonicNs: lastSnap?.monotonicNs, nowWallUnixSeconds: lastSnap?.wallUnixSeconds),
                    ]
                }
                let events: [[String: Any]] = result.journalEvents.map { ev in
                    var dict: [String: Any] = [
                        "id": ev.id,
                        "monotonicNs": ev.monotonicNs,
                        "kind": ev.kind.rawValue,
                        "level": ev.level.shortKey,
                        "sourceKey": ev.sourceKey,
                        "summary": ev.summary,
                        "repeatCount": ev.repeatCount,
                    ]
                    if let detail = ev.detail { dict["detail"] = detail }
                    return dict
                }
                var payload: [String: Any] = [
                    "pack": pack.id,
                    "mode": replayMode.rawValue,
                    "theme": (theme ?? PackTheme.default).id.rawValue,
                    "frameCount": result.frameCount,
                    "attention": result.finalAttention.shortKey,
                    "provenance": provenance,
                    "events": events,
                    "hitMapTargets": result.finalHitMap.targets.count,
                    "ruleActivations": result.ruleActivations,
                    "ruleTransitions": transitions,
                    "collapseTransitions": result.collapseTransitions,
                    "projectedTableRows": result.projectedTableRows,
                    "renderedTexts": result.renderedTexts,
                    "avgEvalUs": result.avgEvalUs,
                    "p95EvalUs": result.p95EvalUs,
                ]
                if showHitMap {
                    payload["hitMap"] = result.finalHitMap.targets.map { t -> [String: Any] in
                        var d: [String: Any] = [
                            "id": t.id,
                            "panel": t.panelID,
                            "kind": t.kind.rawValue,
                            "title": t.title,
                            "level": t.attentionLevel.shortKey,
                            "rect": ["x": t.rect.x, "y": t.rect.y, "w": t.rect.width, "h": t.rect.height],
                            "actions": t.actions.map(\.label),
                        ]
                        if let why = t.whyHighlighted { d["why"] = why }
                        return d
                    }
                }
                try printJSON(payload)
            } else {
                print(String(format: "Replay %@ [%@/%@] attention=%@ frames=%d transitions=%d events=%d collapses=%d rows=%d avg=%.1fµs p95=%.1fµs",
                             pack.id, (theme ?? PackTheme.default).id.rawValue, replayMode.rawValue,
                             result.finalAttention.shortKey,
                             result.frameCount, result.ruleTransitions.count, result.journalEvents.count, result.collapseTransitions,
                             result.projectedTableRows, result.avgEvalUs, result.p95EvalUs))
                for t in result.ruleTransitions {
                    let verb = t.entered ? "ENTER" : "EXIT"
                    print("  #\(t.frameIndex) \(verb) panel=\(t.panelID) chrome=\(t.chrome.rawValue)")
                }
                if !result.finalProvenance.isEmpty {
                    let lastSnap = snapshots.last
                    print("  Why highlighted:")
                    for p in result.finalProvenance {
                        let scope = p.panelID ?? "global"
                        let why = p.explanation(nowMonotonicNs: lastSnap?.monotonicNs, nowWallUnixSeconds: lastSnap?.wallUnixSeconds)
                        print("    [\(p.attentionLevel.shortKey)] \(scope): \(why)")
                    }
                }
                if !result.journalEvents.isEmpty {
                    print("  Journal:")
                    for ev in result.journalEvents {
                        print("    [\(ev.level.shortKey)] \(ev.formattedLine())")
                    }
                }
                if showHitMap {
                    print("  HitMap (\(result.finalHitMap.targets.count) targets):")
                    for t in result.finalHitMap.targets {
                        let acts = t.actions.map(\.label).joined(separator: ", ")
                        print("    [\(t.kind.rawValue)/\(t.attentionLevel.shortKey)] \(t.title) @ (\(Int(t.rect.x)),\(Int(t.rect.y)) \(Int(t.rect.width))x\(Int(t.rect.height))) -> \(acts)")
                    }
                }
            }
        } else if command == "bench" {
            var tracePath: String? = nil
            var packTarget = "builtin:\(BuiltInPacks.defaultID)"
            var theme: PackTheme? = nil
            var benchMode = PackMode.full
            var benchIters: Int? = nil
            var i = 0
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--json" { continue }
                guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                let val = options[i]; i += 1
                switch tok {
                case "--trace": tracePath = val
                case "--pack": packTarget = val
                case "--theme":
                    guard let tid = PackThemeID.parse(val) else { throw PackValidationError("Invalid --theme '\(val)'") }
                    theme = PackTheme.theme(for: tid)
                case "--mode":
                    guard let m = PackMode(rawValue: val.lowercased()) else { throw PackValidationError("Invalid --mode '\(val)'") }
                    benchMode = m
                case "--iterations":
                    guard let n = Int(val), n > 0, n <= 100_000 else { throw PackValidationError("Invalid --iterations (1..100000)") }
                    benchIters = n
                default:
                    throw PackValidationError("Unknown bench option '\(tok)'")
                }
            }
            if let tracePath {
                let iters = benchIters ?? 50
                let traceURL = URL(fileURLWithPath: (tracePath as NSString).expandingTildeInPath)
                let snapshots = try TelemetryTraceCodec.loadNDJSON(from: traceURL)
                let pack = try PackCompiler.compileTarget(packTarget, theme: theme)
                let fixture = PackCompiler.standardDisplayFixtures[0]
                var allFrameTimesUs: [Double] = []
                allFrameTimesUs.reserveCapacity(snapshots.count * iters)
                for _ in 0..<iters {
                    let result = try TelemetryTraceReplayer.evaluate(
                        snapshots: snapshots,
                        pack: pack,
                        mode: benchMode,
                        displaySize: fixture.size,
                        visibleRect: fixture.visibleRect,
                        backingScale: fixture.backingScale
                    )
                    allFrameTimesUs.append(contentsOf: result.frameTimesUs)
                }
                allFrameTimesUs.sort()
                let totalFrames = allFrameTimesUs.count
                let avgFrameUs = allFrameTimesUs.isEmpty ? 0 : allFrameTimesUs.reduce(0, +) / Double(totalFrames)
                let p95FrameUs = nearestRankPercentile(allFrameTimesUs, fraction: 0.95)
                if asJSON {
                    try printJSON([
                        "kind": "trace-replay",
                        "pack": pack.id,
                        "theme": (theme ?? PackTheme.default).id.rawValue,
                        "mode": benchMode.rawValue,
                        "framesPerIteration": snapshots.count,
                        "iterations": iters,
                        "totalFrames": totalFrames,
                        "avgFrameUs": avgFrameUs,
                        "p95FrameUs": p95FrameUs,
                    ])
                } else {
                    print(String(format: "trace-bench %@ [%@/%@] avg %.2f µs/frame  p95 %.2f µs/frame (%d frames x %d iters)",
                                 pack.id, (theme ?? PackTheme.default).id.rawValue, benchMode.rawValue,
                                 avgFrameUs, p95FrameUs, snapshots.count, iters))
                }
            } else {
                let iters = benchIters ?? 1000
                let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
                let benchEngine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: feedsDir))
                let fastCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .networkRoute]
                var durations: [Double] = []
                durations.reserveCapacity(iters)
                for _ in 0..<iters {
                    let start = DarwinSystemProbe.monotonicContinuousNanoseconds()
                    _ = benchEngine.sample(at: start, capabilities: fastCaps)
                    let end = DarwinSystemProbe.monotonicContinuousNanoseconds()
                    durations.append(Double(end &- start) / 1000.0)
                }
                durations.sort()
                let avg = durations.reduce(0, +) / Double(iters)
                let p95 = durations[min(durations.count - 1, Int(ceil(Double(iters) * 0.95)) - 1)]
                if asJSON {
                    try printJSON(["kind": "live-sample", "iterations": iters, "avgUs": avg, "p95Us": p95])
                } else {
                    print(String(format: "avg %.2f µs  p95 %.2f µs (%d samples)", avg, p95, iters))
                }
            }
        } else if command == "metrics" {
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
            let pack = try PackCompiler.compileTarget(target, theme: simTheme)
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
            let pack = try PackCompiler.compileTarget(path, theme: valTheme)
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
