import Foundation
import Darwin
import TelemetryCore
import UnderlayRuntime

let usage = """
Usage: underlay-cli [--once | --watch | --bench] [--interval-ms N] [--count N] [--iterations N] [--json]
       underlay-cli metrics [--json]
       underlay-cli list-packs [--json]
       underlay-cli validate-pack <path|builtin:id> [--all-aspects] [--json]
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
    if group == .perCore { return "perCore" }; if group == .network { return "network" }; if group == .processes { return "processes" }; return "coreFast"
}
let commandArgs = Array(CommandLine.arguments.dropFirst())
if let command = commandArgs.first, ["metrics", "list-packs", "validate-pack"].contains(command) {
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
        } else {
            let paths = options.filter { !$0.hasPrefix("--") }
            guard paths.count == 1, options.allSatisfy({ !$0.hasPrefix("--") || ["--json", "--all-aspects"].contains($0) }) else { throw PackValidationError("Expected validate-pack <path|builtin:id> [--all-aspects] [--json]") }
            let path = paths[0], data: Data
            if path.hasPrefix("builtin:") {
                guard let source = BuiltInPacks.all.first(where: { $0.id == String(path.dropFirst(8)) }) else { throw PackValidationError("Unknown built-in pack") }
                data = Data(source.json5.utf8)
            } else {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                data = try PackCompiler.loadPackFile(at: url)
            }
            let pack = try PackCompiler.compile(data: data).get()
            let fixtures = options.contains("--all-aspects") ? PackCompiler.standardDisplayFixtures : Array(PackCompiler.standardDisplayFixtures.prefix(1))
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
let engine = TelemetryEngine(probe: DarwinSystemProbe(), maxSampleGapSeconds: max(60.0, Double(effectiveIntervalMs) / 1000.0 * 2.5))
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
        print("CPU \(q.cpuPercent)%  Memory \(q.memoryPercent)% (\(q.memoryPressure.label))  \(q.networkInterface) ↓\(q.rxKBPerSec) ↑\(q.txKBPerSec) KiB/s")
    }
    fflush(stdout)
}
switch mode {
case .once:
    _ = engine.sample(at: now()); pause(effectiveIntervalMs); output(engine.sample(at: now()))
case .watch:
    _ = engine.sample(at: now())
    var emitted = 0
    while count == 0 || emitted < count { pause(effectiveIntervalMs); output(engine.sample(at: now())); emitted += 1 }
case .bench:
    var durations = [Double](); durations.reserveCapacity(iterations)
    for _ in 0..<iterations { let start = now(); _ = engine.sample(at: start); durations.append(Double(now() - start) / 1000) }
    durations.sort()
    let average = durations.reduce(0, +) / Double(iterations)
    print(String(format: "avg %.2f µs  p95 %.2f µs (%d samples)", average, durations[Int(ceil(Double(iterations) * 0.95)) - 1], iterations))
}
