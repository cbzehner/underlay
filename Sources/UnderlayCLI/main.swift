import Foundation
import Darwin
import TelemetryCore

let usage = """
Usage: underlay-cli [--once | --watch | --bench] [--interval-ms N] [--count N] [--iterations N] [--json]
  --once       Sample twice and print a summary (default; interval 500 ms)
  --watch      Print each sample (default interval 2000 ms; count 0 runs forever)
  --bench      Measure synchronous sampling (default 1000 iterations)
  --json       Print snapshots as JSON
"""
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
