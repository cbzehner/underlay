import Darwin
import Foundation
import Testing
@testable import TelemetryCore

@Suite struct TelemetryCoreTests {
    final class Trace: SystemProbe {
        var samples: [RawSystemSample]
        var index = 0
        init(_ samples: [RawSystemSample]) { self.samples = samples }
        func readSample() -> RawSystemSample { defer { index += 1 }; return samples[min(index, samples.count - 1)] }
    }
    func memory(internalPages: UInt64 = 10, purgeable: UInt64 = 2) -> RawMemoryStats {
        RawMemoryStats(totalBytes: 1_638_400, pageSize: 16_384, activePages: 0, inactivePages: 0, wiredPages: 3, freePages: 0, speculativePages: 0, internalPages: internalPages, purgeablePages: purgeable, externalPages: 5, compressorPages: 4, swapUsedBytes: 123, swapTotalBytes: 456, pressure: .warning)
    }
    func raw(_ ticks: [CoreCPUTicks] = [], _ network: RawNetworkStats? = nil, _ mem: RawMemoryStats? = nil) -> RawSystemSample {
        RawSystemSample(cpuTicks: ticks, perfLevels: [], memory: mem ?? memory(), network: network)
    }
    func tick(_ u: UInt32, _ s: UInt32, _ i: UInt32, _ n: UInt32 = 0) -> CoreCPUTicks { CoreCPUTicks(user: u, system: s, idle: i, nice: n) }
    func net(_ name: String = "en0", _ rx: UInt64, _ tx: UInt64 = 0) -> RawNetworkStats { RawNetworkStats(interfaceName: name, rxBytes: rx, txBytes: tx) }
    @Test func testRingBuffer() {
        var ring = RingBuffer<Int>(capacity: 2)
        #expect(ring.isEmpty); #expect(ring.latest == nil)
        ring.append(1); ring.append(2); ring.append(3)
        #expect(ring.count == 2); #expect(ring[0] == 2); #expect(ring.latest == 3); #expect(ring.orderedElements() == [2, 3])
    }
    @Test func testCPUAndRecovery() {
        let a = [tick(0, 0, 0), tick(UInt32.max - 5, 0, 0)]
        let b = [tick(20, 10, 70, 10), tick(10, 0, 84)]
        let engine = TelemetryEngine(probe: Trace([raw(a), raw(b), raw(b), raw([b[0]]), raw([tick(30, 20, 150, 10)])]))
        #expect(engine.sample(at: 0).cpu.idle == 1)
        let cpu = engine.sample(at: 1).cpu
        #expect(abs(cpu.perCoreBusy[0] - 40.0 / 110) < 0.00001)
        #expect(abs(cpu.perCoreBusy[1] - 16.0 / 100) < 0.00001)
        #expect(abs(cpu.totalBusy - 56.0 / 210) < 0.00001)
        #expect(engine.sample(at: 2).cpu.idle == 1)
        #expect(engine.sample(at: 3).cpu.totalBusy == 0)
        #expect(abs(engine.sample(at: 4).cpu.totalBusy - 0.2) < 0.00001)
    }
    @Test func testMemory() {
        let engine = TelemetryEngine(probe: Trace([raw(), raw([], nil, memory(internalPages: 1, purgeable: 2))]))
        let m = engine.sample(at: 0).memory
        #expect(m.appBytes == 8 * 16_384); #expect(m.usedBytes == 15 * 16_384)
        #expect(m.cachedFilesBytes == 7 * 16_384); #expect(abs(m.usedFraction - 0.15) < 0.00001)
        #expect(m.swapUsedBytes == 123); #expect(m.swapTotalBytes == 456); #expect(m.pressure == .warning)
        #expect(engine.sample(at: 1).memory.appBytes == 0)
        #expect(MemoryPressureLevel(rawValue: 4) == .critical); #expect(MemoryPressureLevel(rawValue: 3) == nil); #expect(MemoryPressureLevel.unknown.label == "Unknown")
    }
    @Test func testNetworkResetsAndFloor() {
        let samples = [net("en0", 0), net("en0", 1023), net("en0", 2047), net("en1", 99999), net("en1", 1), net("en1", 2), net("en1", 3), net("en1", 4), net("en1", 5)]
        let engine = TelemetryEngine(probe: Trace(samples.map { raw([], $0) }), maxSampleGapSeconds: 2)
        #expect(engine.sample(at: 1_000_000_000).network.isBaseline)
        #expect(engine.sample(at: 2_000_000_000).quantized.rxKBPerSec == 0)
        #expect(engine.sample(at: 3_000_000_000).quantized.rxKBPerSec == 1)
        #expect(engine.sample(at: 4_000_000_000).network.isBaseline)
        #expect(engine.sample(at: 5_000_000_000).network.isBaseline)
        #expect(engine.sample(at: 9_000_000_000).network.isBaseline)
        #expect(engine.sample(at: 9_000_000_000).network.isBaseline)
        #expect(engine.sample(at: 8_000_000_000).network.isBaseline)
        #expect(!engine.sample(at: 9_000_000_000).network.isBaseline)
    }
    @Test func testReplayAndNilNetwork() {
        let trace = [raw([tick(1, 2, 3)], net("en0", UInt64(UInt32.max) + 100)), raw([tick(2, 3, 5)], net("en0", UInt64(UInt32.max) + 2148)), raw()]
        func run() -> [TelemetrySnapshot] { let e = TelemetryEngine(probe: Trace(trace), historyCapacity: 2); let result = (1...3).map { e.sample(at: UInt64($0) * 1_000_000_000) }; #expect(e.cpuHistory.count == 2); #expect(e.lastSnapshot == result.last); return result }
        let result = run(); #expect(result == run()); #expect(result[1].network.rxBytesPerSec == 2048); #expect(result[2].network.interfaceName == "none"); #expect(result[2].network.isBaseline)
    }
    @Test func testLiveProbe() {
        let probe = DarwinSystemProbe()
        let result = probe.readSample()
        #expect(result.memory.totalBytes > 0); #expect(result.memory.pageSize >= 4096); #expect(!result.cpuTicks.isEmpty)
        #expect(result.host.uptimeSeconds > 0)
        #expect(DarwinSystemProbe.monotonicContinuousNanoseconds() > 0)
        let fastOnly = probe.readSample(capabilities: [.coreFast])
        #expect(fastOnly.network == nil)
        #expect(fastOnly.power == nil)
        let withPower = probe.readSample(capabilities: [.coreFast, .power])
        #expect(withPower.power != nil)
        #expect(fastOnly.storage == nil)
        let withStorage = probe.readSample(capabilities: [.coreFast, .storage, .storagePurgeable])
        #expect(withStorage.storage?.space != nil)
        #expect((withStorage.storage?.space?.totalBytes ?? 0) > 0)
        #expect(withStorage.storage?.devices != nil)
        let procProbe = DarwinProcessProbe()
        let me = getpid()
        #expect(procProbe.listPIDs().contains(me))
        if case .usage(let u) = procProbe.readUsage(pid: me) {
            #expect(u.footprintBytes > 0)
            #expect(DarwinProcessProbe.verifyStartAbstime(pid: me, expected: u.startAbstime))
        } else { Issue.record("Expected readable rusage for self pid") }
        #expect(procProbe.name(pid: me) != nil)
        #expect(procProbe.executablePath(pid: me) != nil)
        #expect(procProbe.parentPid(pid: me) != nil)
        #expect(procProbe.workingDirectoryPath(pid: me) != nil)
        #expect(procProbe.argvPrefix(pid: me, maxArgs: 4) == Array(CommandLine.arguments.prefix(4)))
        #expect(procProbe.currentAbsoluteTime() > 0)
        #expect(DarwinProcessProbe.ownerUID(pid: me) == getuid())
    }
    @Test func interleavedCapabilitiesPreserveBaselines() {
        let engine = TelemetryEngine(probe: Trace([
            raw([tick(0, 0, 0)], net("en0", 1_000, 500)),
            raw([tick(0, 0, 0)], nil),
            raw([tick(20, 0, 80)], net("en0", 5_000, 1_500)),
            raw([], net("en0", 9_000, 2_500)),
            raw([tick(40, 0, 160)], net("en0", 9_000, 2_500)),
        ]), maxSampleGapSeconds: 60)
        _ = engine.sample(at: 1_000_000_000, capabilities: [.coreFast, .network])
        _ = engine.sample(at: 2_000_000_000, capabilities: [.coreFast])
        let s3 = engine.sample(at: 3_000_000_000, capabilities: [.coreFast, .network])
        #expect(!s3.network.isBaseline)
        #expect(abs(s3.network.rxBytesPerSec - 2_000) < 0.01)
        #expect(engine.netRxHistory.count == 2)
        let s4 = engine.sample(at: 4_000_000_000, capabilities: [.network])
        #expect(!s4.network.isBaseline)
        #expect(abs(s4.network.rxBytesPerSec - 4_000) < 0.01)
        let s5 = engine.sample(at: 5_000_000_000, capabilities: [.coreFast])
        #expect(abs(s5.cpu.totalBusy - 0.2) < 0.001)
    }
    final class ProcessTrace: ProcessProbe {
        var frames: [[Int32: ProcessReadResult]]
        var paths: [Int32: String] = [:]
        var ppids: [Int32: Int32] = [:]
        var abstimes: [UInt64] = []
        var index = 0
        var scans = 0
        var metaLookups = 0
        init(_ frames: [[Int32: ProcessReadResult]], paths: [Int32: String] = [:], ppids: [Int32: Int32] = [:], abstimes: [UInt64] = []) {
            self.frames = frames; self.paths = paths; self.ppids = ppids; self.abstimes = abstimes
        }
        func listPIDs() -> [Int32] { scans += 1; return Array(frames[index].keys) }
        func readUsage(pid: Int32) -> ProcessReadResult { frames[index][pid] ?? .exited }
        func name(pid: Int32) -> String? { "proc\(pid)\n" }
        func executablePath(pid: Int32) -> String? { metaLookups += 1; return paths[pid] }
        func parentPid(pid: Int32) -> Int32? { ppids[pid] }
        func currentAbsoluteTime() -> UInt64 { abstimes.isEmpty ? 0 : abstimes[min(index, abstimes.count - 1)] }
        func advance() { index = min(index + 1, frames.count - 1) }
    }
    func usage(_ start: UInt64, _ time: UInt64, _ memory: UInt64 = 1, wakeups: UInt64 = 0, diskRead: UInt64 = 0, diskWrite: UInt64 = 0) -> ProcessReadResult {
        .usage(RawProcessUsage(startAbstime: start, userTime: time, systemTime: 0, footprintBytes: memory, pkgIdleWakeups: wakeups, diskReadBytes: diskRead, diskWriteBytes: diskWrite))
    }
    @Test func processWindowsAndErrors() {
        let trace = ProcessTrace([[1: usage(10, 0), 2: .denied, 3: .exited, 0: .denied], [1: usage(10, 24_000_000), 2: .denied, 3: .exited]])
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 125, timebaseDenom: 3, maxSampleGapSeconds: 2, selfPid: 999_999)
        let first = sampler.sample(at: 1_000_000_000, hostTicks: [tick(0, 0, 0), tick(0, 0, 0)])
        #expect(first.isBaseline); #expect(first.otherCpuPercent == nil); #expect(first.deniedCount == 1)
        trace.advance()
        let next = sampler.sample(at: 2_000_000_000, hostTicks: [tick(100, 0, 0), tick(50, 0, 50)])
        #expect(!next.isBaseline); #expect(abs(next.topCpu[0].cpuPercent - 100) < 0.00001)
        #expect(abs((next.otherCpuPercent ?? -1) - 50) < 0.00001)
        #expect(next.deniedCount == 1); #expect(next.topCpu[0].name == "proc1")
        let gap = sampler.sample(at: 5_000_000_000, hostTicks: [tick(200, 0, 0), tick(100, 0, 100)])
        #expect(gap.isBaseline); #expect(gap.otherCpuPercent == nil); #expect(gap.topCpu[0].cpuPercent == 0)
    }
    @Test func processPIDReuseAndCapabilities() {
        let trace = ProcessTrace([[1: usage(10, 1)], [1: usage(11, 24_000_001)]])
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 125, timebaseDenom: 3, maxSampleGapSeconds: 10, selfPid: 999_999)
        let engine = TelemetryEngine(probe: Trace([raw([tick(0, 0, 0)]), raw([tick(1, 0, 1)]), raw([tick(2, 0, 2)]), raw([tick(3, 0, 3)])]), processSampler: sampler)
        #expect(engine.sample(at: 1, capabilities: [.coreFast]).processes == nil)
        #expect(trace.scans == 0)
        let first = engine.sample(at: 1_000_000_000, capabilities: [.processes]).processes
        #expect(first?.isBaseline == true)
        trace.advance()
        let second = engine.sample(at: 2_000_000_000, capabilities: [.processes]).processes
        #expect(second?.topCpu.first?.cpuPercent == 0)
        #expect(engine.sample(at: 3_000_000_000, capabilities: [.coreFast]).processes == second)
        engine.resetProcessBaselines()
        #expect(engine.sample(at: 4_000_000_000, capabilities: [.processes]).processes?.isBaseline == true)
    }

    @Test func runawayHistoricalOrphanAndFalsePositives() {
        // Timebase 1:1 (1 abstime unit = 1 ns) for crystal-clear test arithmetic.
        let sec: UInt64 = 1_000_000_000
        let startOld: UInt64 = 100 * sec
        let now0: UInt64 = startOld + 23 * 3600 * sec // 23h awake
        // PID 10: orphaned zsh spinning ~99% for 23h (ppid=1, /bin/zsh) -> should flag .orphanCpu on Tick 2!
        // PID 11: 5-day browser with low lifetime avg (1%) having a brief 100% spike -> must NOT trigger historical!
        // PID 12: 60s compiler build at 100% -> must NOT trigger (< 300s AC / < 180s battery)!
        // PID 13: macOS .app bundle with ppid=1 spinning 23h -> .highCpu (NOT .orphanCpu)!
        let buildStart: UInt64 = now0 - 60 * sec
        let f0: [Int32: ProcessReadResult] = [
            10: usage(startOld, 22 * 3600 * sec),
            11: usage(startOld, 800 * sec),
            12: usage(buildStart, 60 * sec),
            13: usage(startOld, 22 * 3600 * sec),
        ]
        let f1: [Int32: ProcessReadResult] = [
            10: usage(startOld, 22 * 3600 * sec + 4 * sec),
            11: usage(startOld, 800 * sec + 4 * sec),
            12: usage(buildStart, 64 * sec),
            13: usage(startOld, 22 * 3600 * sec + 4 * sec),
        ]
        let f2: [Int32: ProcessReadResult] = [
            10: usage(startOld, 22 * 3600 * sec + 8 * sec),
            11: usage(startOld, 800 * sec + 8 * sec),
            12: usage(buildStart, 68 * sec),
            13: usage(startOld, 22 * 3600 * sec + 8 * sec),
        ]
        let trace = ProcessTrace(
            [f0, f1, f2],
            paths: [10: "/bin/zsh", 11: "/Applications/Chrome.app/Contents/MacOS/Chrome", 12: "/usr/bin/clang", 13: "/Applications/Encoder.app/Contents/MacOS/Encoder"],
            ppids: [10: 1, 11: 1, 12: 500, 13: 1],
            abstimes: [now0, now0 + 4 * sec, now0 + 8 * sec]
        )
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 30, selfPid: 999_999)
        let s0 = sampler.sample(at: 10 * sec, hostTicks: [])
        #expect(s0.runaways.isEmpty)
        trace.advance()
        let s1 = sampler.sample(at: 14 * sec, hostTicks: [])
        #expect(s1.runaways.isEmpty) // Needs 2 consecutive hot ticks!
        #expect(trace.metaLookups == 0) // Zero proc_pidpath calls when unflagged!
        trace.advance()
        let s2 = sampler.sample(at: 18 * sec, hostTicks: [])
        #expect(s2.runaways.count == 2)
        #expect(s2.runaways[0].key.pid == 10 && s2.runaways[0].flag == .orphanCpu)
        #expect(s2.runaways[1].key.pid == 13 && s2.runaways[1].flag == .highCpu)
        #expect(s2.runaways[0].executablePath == "/bin/zsh" && s2.runaways[0].parentPid == 1)
    }

    @Test func runawayLeakyBucketBatteryWakeupsAndReset() {
        let sec: UInt64 = 1_000_000_000
        let start: UInt64 = 1_000 * sec
        // Simulate 10s steps: PID 20 burns 80% CPU live; PID 21 does 400 wakeups/s at 5% CPU.
        var frames: [[Int32: ProcessReadResult]] = []
        var abstimes: [UInt64] = []
        for step in 0...25 {
            let t = UInt64(step) * 10
            let cpu20 = step <= 20 ? UInt64(step) * 8 * sec : UInt64(20) * 8 * sec // cools down after step 20
            let cpu21 = UInt64(step) * (sec / 2) // 5% CPU
            let wakes21 = UInt64(step) * 4_000 // 400/s
            frames.append([
                20: usage(start, cpu20),
                21: usage(start, cpu21, wakeups: wakes21),
            ])
            abstimes.append(start + t * sec)
        }
        let trace = ProcessTrace(frames, paths: [20: "/usr/local/bin/worker", 21: "/usr/local/bin/poller"], ppids: [20: 42, 21: 42], abstimes: abstimes)
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 30, selfPid: 999_999)
        var lastSnap = sampler.sample(at: 10 * sec, hostTicks: [], isOnBattery: true)
        for step in 1...12 {
            trace.advance()
            lastSnap = sampler.sample(at: UInt64(10 + step * 10) * sec, hostTicks: [], isOnBattery: true)
        }
        // At 120s on battery: PID 21 hits wakeup storm (.wakeups), PID 20 still < 180s!
        #expect(lastSnap.runaways.contains { $0.key.pid == 21 && $0.flag == .wakeups })
        #expect(!lastSnap.runaways.contains { $0.key.pid == 20 })
        for step in 13...18 {
            trace.advance()
            lastSnap = sampler.sample(at: UInt64(10 + step * 10) * sec, hostTicks: [], isOnBattery: true)
        }
        // At 180s on battery: PID 20 hits sustained CPU (.highCpu)!
        #expect(lastSnap.runaways.contains { $0.key.pid == 20 && $0.flag == .highCpu })
        // Switching to AC clears battery-only wakeup flag immediately while keeping CPU runaway!
        trace.advance()
        let onAC = sampler.sample(at: UInt64(10 + 19 * 10) * sec, hostTicks: [], isOnBattery: false)
        #expect(!onAC.runaways.contains { $0.key.pid == 21 })
        #expect(onAC.runaways.contains { $0.key.pid == 20 && $0.flag == .highCpu })
        // Cool down for 30s (steps 21..24) clears PID 20!
        for step in 20...24 {
            trace.advance()
            lastSnap = sampler.sample(at: UInt64(10 + step * 10) * sec, hostTicks: [], isOnBattery: false)
        }
        #expect(!lastSnap.runaways.contains { $0.key.pid == 20 })
    }

    @Test func runawayLongHotClearsIn30sSamePowerSource() {
        let sec: UInt64 = 1_000_000_000
        let start: UInt64 = 1_000 * sec
        // PID 30 burns 100% CPU for 1 full hour (360 steps * 10s), then drops to 0% CPU on AC.
        // Must clear after 30s of idle (NOT 28 minutes!).
        var frames: [[Int32: ProcessReadResult]] = []
        var abstimes: [UInt64] = []
        for step in 0...364 {
            let cpuSec = UInt64(min(step, 360)) * 10 * sec
            frames.append([30: usage(start, cpuSec)])
            abstimes.append(start + UInt64(step) * 10 * sec)
        }
        let trace = ProcessTrace(frames, paths: [30: "/usr/local/bin/encoder"], ppids: [30: 500], abstimes: abstimes)
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 30, selfPid: 999_999)
        var snap = sampler.sample(at: 10 * sec, hostTicks: [], isOnBattery: false)
        for step in 1...360 {
            trace.advance()
            snap = sampler.sample(at: UInt64(10 + step * 10) * sec, hostTicks: [], isOnBattery: false)
        }
        #expect(snap.runaways.contains { $0.key.pid == 30 && $0.flag == .highCpu && $0.observedHotSeconds >= 3500 })
        // 20s idle: still flagged
        for step in 361...362 {
            trace.advance()
            snap = sampler.sample(at: UInt64(10 + step * 10) * sec, hostTicks: [], isOnBattery: false)
        }
        #expect(snap.runaways.contains { $0.key.pid == 30 })
        // 30s idle (step 363): cleared cleanly on the same AC power source!
        trace.advance()
        snap = sampler.sample(at: UInt64(10 + 363 * 10) * sec, hostTicks: [], isOnBattery: false)
        #expect(snap.runaways.isEmpty)
    }

    @Test func fullScanTopWakeupsFreshnessCoverageAndWallClock() {
        let sec: UInt64 = 1_000_000_000
        // topLimit = 2: PIDs 10 & 11 dominate CPU and memory; PID 12 has tiny CPU/mem but highest wakeups.
        // Full-scan ranking must surface PID 12 at topWakeups[0] and resolve its name!
        let f0: [Int32: ProcessReadResult] = [
            10: usage(100, 0, 500, wakeups: 0),
            11: usage(100, 0, 400, wakeups: 100),
            12: usage(100, 0, 10, wakeups: 1_000),
            13: usage(100, 0, 5, wakeups: 200),
            14: .denied,
        ]
        let f1: [Int32: ProcessReadResult] = [
            10: usage(100, 2 * sec, 500, wakeups: 20),       // 100% CPU, 10 wkups/s
            11: usage(100, 1 * sec, 400, wakeups: 300),      // 50% CPU, 100 wkups/s
            12: usage(100, 0, 10, wakeups: 2_000),           // 0% CPU, 500 wkups/s (not in topCpu or topMem!)
            13: usage(100, 0, 5, wakeups: 200),              // 0% CPU, 0 wkups/s (excluded from topWakeups)
            14: .denied,
        ]
        let trace = ProcessTrace([f0, f1])
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 10, topLimit: 2, selfPid: 999_999)
        let engine = TelemetryEngine(probe: Trace([raw([tick(0, 0, 0)]), raw([tick(10, 0, 90)]), raw([tick(20, 0, 180)])]), maxSampleGapSeconds: 10, processSampler: sampler)

        let s0 = engine.sample(at: 1 * sec, wallUnixSeconds: 1_700_000_001.5, capabilities: [.coreFast, .processes])
        #expect(s0.wallUnixSeconds == 1_700_000_001.5)
        #expect(s0.processes?.status.freshness == .baseline)
        #expect(s0.processes?.status.coverage == SampleCoverage(observedCount: 4, deniedCount: 1))
        #expect(s0.processes?.topWakeups.isEmpty == true)

        trace.advance()
        let s1 = engine.sample(at: 3 * sec, wallUnixSeconds: 1_700_000_003.5, capabilities: [.coreFast, .processes])
        let procs = s1.processes!
        #expect(procs.status.freshness == .live)
        #expect(procs.status.updatedMonotonicNs == 3 * sec)
        #expect(procs.observedCount == 4 && procs.deniedCount == 1)
        #expect(procs.status.coverage?.isPartial == true)
        #expect(procs.topCpu.map(\.key.pid) == [10, 11])
        #expect(procs.topMem.map(\.key.pid) == [10, 11])
        #expect(procs.topWakeups.map(\.key.pid) == [12, 11])
        #expect(procs.topWakeups[0].name == "proc12")
        #expect(abs(procs.topWakeups[0].pkgWakeupsPerSec - 500.0) < 0.001)
        #expect(abs(procs.totalPkgWakeupsPerSec - 610.0) < 0.001)

        // Sampling only coreFast past maxSampleGapSeconds marks cached processes stale without dropping rows.
        let s2 = engine.sample(at: 20 * sec, capabilities: [.coreFast])
        #expect(s2.processes?.status.freshness == .stale)
        #expect(s2.processes?.topWakeups.map(\.key.pid) == [12, 11])

        // All-denied scan reports .permissionDenied freshness.
        let deniedSampler = ProcessSampler(probe: ProcessTrace([[1: .denied, 2: .denied]]), timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 10, selfPid: 999_999)
        let deniedSnap = deniedSampler.sample(at: 1 * sec, hostTicks: [])
        #expect(deniedSnap.status.freshness == .permissionDenied)
        #expect(deniedSnap.status.coverage == SampleCoverage(observedCount: 0, deniedCount: 2))

        // Failed PID scan (0 observed, 0 denied) reports .unavailable and resets baseline so recovery starts clean.
        let emptyTrace = ProcessTrace([[10: usage(100, 0)], [:], [10: usage(100, 2 * sec)]])
        let emptySampler = ProcessSampler(probe: emptyTrace, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 10, selfPid: 999_999)
        _ = emptySampler.sample(at: 1 * sec, hostTicks: [tick(0, 0, 0)])
        emptyTrace.advance()
        let failedSnap = emptySampler.sample(at: 2 * sec, hostTicks: [tick(50, 0, 50)])
        #expect(failedSnap.status.freshness == .unavailable)
        #expect(failedSnap.otherCpuPercent == nil)
        #expect(failedSnap.status.coverage == SampleCoverage(observedCount: 0, deniedCount: 0))
        emptyTrace.advance()
        let recoveredSnap = emptySampler.sample(at: 3 * sec, hostTicks: [tick(100, 0, 100)])
        #expect(recoveredSnap.isBaseline)
        #expect(recoveredSnap.status.freshness == .baseline)
        #expect(recoveredSnap.otherCpuPercent == nil)
        #expect(recoveredSnap.topCpu.first?.cpuPercent == 0)

        // ProcessSnapshot.init infers .unavailable when 0 observed and 0 denied.
        let inferredUnavail = ProcessSnapshot(topCpu: [], topMem: [], deniedCount: 0, otherCpuPercent: nil, isBaseline: false, observedCount: 0)
        #expect(inferredUnavail.status.freshness == .unavailable)
    }

    @Test func powerThermalAssertionsHistoryAndStaleness() {
        let sec: UInt64 = 1_000_000_000
        let wall0 = 1_700_000_000.0
        let rawBattery = RawPowerStats(
            source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: 0.64, batteryHealthFraction: 0.96, cycleCount: 101,
            timeRemainingSeconds: 13_500, batteryWatts: -22.4, systemWatts: 22.4, adapterWatts: 0,
            thermalLevel: .fair,
            assertions: [
                RawSleepAssertion(pid: 389, processName: "powerd", assertionType: "PreventUserIdleSystemSleep", assertionName: "Powerd - Prevent sleep while display is on", startUnixSeconds: wall0 - 300),
                RawSleepAssertion(pid: 403, processName: "mds", assertionType: "BackgroundTask", assertionName: "mds.power", startUnixSeconds: wall0 - 600),
                RawSleepAssertion(pid: 68659, processName: "WindowServer", assertionType: "UserIsActive", assertionName: "keyboard", startUnixSeconds: wall0 - 5),
                RawSleepAssertion(pid: 69196, processName: "Amphetamine\t", assertionType: "PreventUserIdleSystemSleep", assertionName: "Keep\nAwake", startUnixSeconds: wall0 - 1200),
                RawSleepAssertion(pid: 69196, processName: "Amphetamine", assertionType: "PreventUserIdleDisplaySleep", assertionName: "Keep Display On", startUnixSeconds: wall0 - 900),
                RawSleepAssertion(pid: 69196, processName: "Amphetamine", assertionType: "PreventUserIdleDisplaySleep", assertionName: "Keep Display On", startUnixSeconds: wall0 - 1500),
                RawSleepAssertion(pid: 500, processName: "backupd", assertionType: "PreventSystemSleep", assertionName: "Time Machine", startUnixSeconds: wall0 - 120),
            ]
        )
        let rawCharging = RawPowerStats(
            source: .ac, hasBattery: true, isCharging: true, isCharged: false, isLowPowerMode: true,
            batteryFraction: 0.70, batteryHealthFraction: 0.96, cycleCount: 101,
            timeRemainingSeconds: 3_600, batteryWatts: 34.5, systemWatts: 25.5, adapterWatts: 60.0,
            thermalLevel: .serious, assertions: []
        )
        let rawDesktop = RawPowerStats(
            source: .ac, hasBattery: false, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: nil, batteryHealthFraction: nil, cycleCount: nil,
            timeRemainingSeconds: nil, batteryWatts: nil, systemWatts: nil, adapterWatts: nil,
            thermalLevel: .nominal, assertions: []
        )
        let trace = Trace([
            RawSystemSample(cpuTicks: [tick(0, 0, 0)], perfLevels: [], memory: memory(), network: nil, power: rawBattery),
            RawSystemSample(cpuTicks: [tick(10, 0, 90)], perfLevels: [], memory: memory(), network: nil, power: rawCharging),
            RawSystemSample(cpuTicks: [tick(20, 0, 180)], perfLevels: [], memory: memory(), network: nil, power: rawDesktop),
            RawSystemSample(cpuTicks: [tick(30, 0, 270)], perfLevels: [], memory: memory(), network: nil, power: nil),
        ])
        let engine = TelemetryEngine(probe: trace, historyCapacity: 8, maxSampleGapSeconds: 10)

        let s0 = engine.sample(at: 1 * sec, wallUnixSeconds: wall0, capabilities: [.coreFast, .power])
        let p0 = s0.power!
        #expect(p0.status.freshness == .live)
        #expect(p0.batteryWatts == -22.4 && p0.systemWatts == 22.4)
        #expect(p0.thermalLevel == .fair)
        // Implicit powerd, BackgroundTask, UserIsActive filtered; duplicate display assertion deduped keeping longest age (1500s).
        #expect(p0.sleepAssertions.count == 3)
        #expect(p0.sleepAssertions[0].scope == .hardSystem && p0.sleepAssertions[0].processName == "backupd")
        #expect(p0.sleepAssertions[1].scope == .display && p0.sleepAssertions[1].ageSeconds == 1500)
        #expect(p0.sleepAssertions[2].scope == .system && p0.sleepAssertions[2].processName == "Amphetamine" && p0.sleepAssertions[2].assertionName == "Keep Awake")

        let s1 = engine.sample(at: 3 * sec, wallUnixSeconds: wall0 + 2, capabilities: [.coreFast, .power])
        #expect(s1.power?.batteryWatts == 34.5 && s1.power?.isCharging == true && s1.power?.isLowPowerMode == true)
        #expect(engine.powerWattsHistory.orderedElements() == [-22.4, 34.5])
        #expect(engine.powerSystemWattsHistory.orderedElements() == [22.4, 25.5])

        // Desktop Mac with no battery keeps status .live without appending bogus zeros to watts history.
        let s2 = engine.sample(at: 5 * sec, wallUnixSeconds: wall0 + 4, capabilities: [.coreFast, .power])
        #expect(s2.power?.status.freshness == .live && s2.power?.hasBattery == false && s2.power?.batteryWatts == nil)
        #expect(engine.powerWattsHistory.count == 2)

        // Omitting .power past maxSampleGapSeconds marks cached power stale.
        let s3 = engine.sample(at: 25 * sec, wallUnixSeconds: wall0 + 24, capabilities: [.coreFast])
        #expect(s3.power?.status.freshness == .stale)

        engine.resetPowerBaselines()
        let s4 = engine.sample(at: 26 * sec, wallUnixSeconds: wall0 + 25, capabilities: [.coreFast])
        #expect(s4.power == nil)

        // Failed assertion query preserves unavailable state while keeping thermal/battery live.
        let failedAssertRaw = RawPowerStats(
            source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: 0.5, thermalLevel: .nominal, assertions: nil
        )
        let failedSnap = PowerProbeLogic.buildSnapshot(raw: failedAssertRaw, monotonicNs: 30 * sec, wallUnixSeconds: wall0)
        #expect(failedSnap.status.freshness == .live && !failedSnap.assertionsAvailable && failedSnap.sleepAssertions.isEmpty)

        // Total assertion count is preserved before 32-row display truncation.
        let manyAssertions = (1...35).map { i in
            RawSleepAssertion(pid: Int32(1000 + i), processName: "worker\(i)", assertionType: "PreventUserIdleSystemSleep", assertionName: "Job \(i)", startUnixSeconds: wall0 - Double(i))
        }
        let manyRaw = RawPowerStats(
            source: .ac, hasBattery: true, isCharging: false, isCharged: true, isLowPowerMode: false,
            thermalLevel: .nominal, assertions: manyAssertions
        )
        let manySnap = PowerProbeLogic.buildSnapshot(raw: manyRaw, monotonicNs: 31 * sec, wallUnixSeconds: wall0)
        #expect(manySnap.assertionsAvailable && manySnap.sleepAssertions.count == 32 && manySnap.totalSleepAssertionCount == 35)
        #expect(PowerProbeLogic.classifyAssertionType("PreventDiskIdle") == .disk)
        #expect(PowerProbeLogic.classifyAssertionType("PreventDiskSleep") == .disk)
    }

    @Test func storageHeadroomClassificationPerDriverDeltasAndPurgeableCache() {
        let giB: UInt64 = 1_073_741_824
        let sec: UInt64 = 1_000_000_000

        // AND-capped headroom thresholds across 64 GiB, 256 GiB, and 8 TiB volumes.
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 100, totalBytes: 0, previous: nil) == nil)
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 200 * giB, totalBytes: 8_192 * giB, previous: nil) == .nominal)
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 59 * giB, totalBytes: 1_024 * giB, previous: nil) == .tight)
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 24 * giB, totalBytes: 1_024 * giB, previous: nil) == .low)
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 9 * giB, totalBytes: 1_024 * giB, previous: nil) == .critical)
        // On a 256 GiB volume, 25 GiB free is tight (< 38.4 GiB) rather than low (< 20.48 GiB).
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 25 * giB, totalBytes: 256 * giB, previous: nil) == .tight)
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 7 * giB, totalBytes: 256 * giB, previous: nil) == .critical)
        // 10% exit hysteresis: stepping up from .critical on 1 TiB requires >= 11 GiB.
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 10 * giB + 500_000_000, totalBytes: 1_024 * giB, previous: .critical) == .critical)
        #expect(StorageProbeLogic.evaluateHeadroom(freeBytes: 12 * giB, totalBytes: 1_024 * giB, previous: .critical) == .low)

        // Block driver classification rules.
        #expect(StorageProbeLogic.isVirtualBlockDevice(conformsToDiskImage: true, protocolCharacteristics: ["Physical Interconnect": "Apple Fabric"], deviceCharacteristics: nil) == true)
        #expect(StorageProbeLogic.isVirtualBlockDevice(conformsToDiskImage: false, protocolCharacteristics: ["Physical Interconnect": "Virtual Interface", "Physical Interconnect Location": "File"], deviceCharacteristics: nil) == true)
        #expect(StorageProbeLogic.isVirtualBlockDevice(conformsToDiskImage: false, protocolCharacteristics: ["Physical Interconnect": "Apple Fabric", "Physical Interconnect Location": "Internal"], deviceCharacteristics: ["Product Name": "APPLE SSD"]) == false)
        #expect(StorageProbeLogic.isVirtualBlockDevice(conformsToDiskImage: false, protocolCharacteristics: nil, deviceCharacteristics: nil) == nil)

        // Multi-tick per-entryID delta tracking, hotplug/eject isolation, purgeable cache & invalidation.
        let ssd0 = RawBlockDeviceStats(entryID: 100, name: "APPLE SSD", isInternal: true, readBytes: 1_000_000, writeBytes: 500_000, readOps: 100, writeOps: 50)
        let ssd1 = RawBlockDeviceStats(entryID: 100, name: "APPLE SSD", isInternal: true, readBytes: 21_000_000, writeBytes: 10_500_000, readOps: 1_100, writeOps: 550)
        let ext1 = RawBlockDeviceStats(entryID: 200, name: "USB SSD", isInternal: false, readBytes: 99_000_000, writeBytes: 88_000_000, readOps: 900, writeOps: 800)
        let ssd2 = RawBlockDeviceStats(entryID: 100, name: "APPLE SSD", isInternal: true, readBytes: 25_000_000, writeBytes: 12_500_000, readOps: 1_300, writeOps: 650)
        let ext2 = RawBlockDeviceStats(entryID: 200, name: "USB SSD", isInternal: false, readBytes: 101_000_000, writeBytes: 89_000_000, readOps: 1_000, writeOps: 850)
        let ssd3 = RawBlockDeviceStats(entryID: 100, name: "APPLE SSD", isInternal: true, readBytes: 27_000_000, writeBytes: 13_500_000, readOps: 1_400, writeOps: 700)

        let sp0 = RawVolumeSpace(mountPath: "/System/Volumes/Data", volumeUUID: "UUID-A", volumeName: "Macintosh HD", totalBytes: 1_000 * giB, freeBytes: 400 * giB, purgeableBytes: nil)
        let sp1 = RawVolumeSpace(mountPath: "/System/Volumes/Data", volumeUUID: "UUID-A", volumeName: "Macintosh HD", totalBytes: 1_000 * giB, freeBytes: 400 * giB, purgeableBytes: 40 * giB)
        let sp2 = RawVolumeSpace(mountPath: "/System/Volumes/Data", volumeUUID: "UUID-A", volumeName: "Macintosh HD", totalBytes: 1_000 * giB, freeBytes: 980 * giB, purgeableBytes: nil)
        let sp3Failed = RawVolumeSpace(mountPath: "/System/Volumes/Data", volumeUUID: "UUID-A", volumeName: "Macintosh HD", totalBytes: 1_000 * giB, freeBytes: 400 * giB, purgeableBytes: nil)

        let trace = Trace([
            RawSystemSample(cpuTicks: [tick(0, 0, 0)], perfLevels: [], memory: memory(), network: nil, storage: RawStorageStats(devices: [ssd0], space: sp0)),
            RawSystemSample(cpuTicks: [tick(10, 0, 90)], perfLevels: [], memory: memory(), network: nil, storage: RawStorageStats(devices: [ssd1, ext1], space: sp1)),
            RawSystemSample(cpuTicks: [tick(20, 0, 180)], perfLevels: [], memory: memory(), network: nil, storage: RawStorageStats(devices: [ssd2, ext2], space: sp2)),
            RawSystemSample(cpuTicks: [tick(30, 0, 270)], perfLevels: [], memory: memory(), network: nil, storage: RawStorageStats(devices: [ssd3], space: sp3Failed)),
        ])
        let engine = TelemetryEngine(probe: trace, historyCapacity: 8, maxSampleGapSeconds: 10)

        // Tick 0: I/O baseline (not appended to history), space live, purgeable unknown (nil).
        let s0 = engine.sample(at: 1 * sec, capabilities: [.coreFast, .storage])
        let d0 = s0.storage!
        #expect(d0.status.freshness == .live && d0.isIOBaseline && d0.spaceAvailable && d0.purgeableBytes == nil)
        #expect(d0.freeBytes == 400 * giB && d0.availableBytes == 400 * giB)
        #expect(engine.diskReadHistory.isEmpty && engine.diskWriteHistory.isEmpty)

        // Tick 1 (dt = 2s): ssd1 delta = 20MB read / 10MB write; newly hotplugged ext1 establishes its own baseline without skewing delta!
        let s1 = engine.sample(at: 3 * sec, capabilities: [.coreFast, .storage, .storagePurgeable])
        let d1 = s1.storage!
        #expect(!d1.isIOBaseline && d1.deviceCount == 2 && d1.primaryDeviceName == "APPLE SSD")
        #expect(abs(d1.readBytesPerSec - 10_000_000) < 0.01)
        #expect(abs(d1.writeBytesPerSec - 5_000_000) < 0.01)
        #expect(abs(d1.readIOPS - 500) < 0.01 && abs(d1.writeIOPS - 250) < 0.01 && abs(d1.totalIOPS - 750) < 0.01)
        #expect(d1.purgeableBytes == 40 * giB && d1.availableBytes == 440 * giB && d1.nonPurgeableUsedBytes == 560 * giB)
        #expect(engine.diskReadHistory.orderedElements() == [10_000_000])

        // Tick 2 (dt = 2s, .storage only): both ssd + ext contribute deltas; cached 40 GiB purgeable clamps cleanly to 20 GiB used!
        let s2 = engine.sample(at: 5 * sec, capabilities: [.coreFast, .storage])
        let d2 = s2.storage!
        #expect(abs(d2.readBytesPerSec - 3_000_000) < 0.01) // (4MB ssd + 2MB ext) / 2s
        #expect(abs(d2.writeBytesPerSec - 1_500_000) < 0.01) // (2MB ssd + 1MB ext) / 2s
        #expect(d2.purgeableBytes == 20 * giB && d2.nonPurgeableUsedBytes == 0 && d2.availableBytes == 1_000 * giB)

        // Tick 3 (dt = 2s, ext ejected, .storagePurgeable requested but returns nil): ssd delta stays intact, failed purgeable clears cache!
        let s3 = engine.sample(at: 7 * sec, capabilities: [.coreFast, .storage, .storagePurgeable])
        let d3 = s3.storage!
        #expect(!d3.isIOBaseline && d3.deviceCount == 1)
        #expect(abs(d3.readBytesPerSec - 1_000_000) < 0.01)
        #expect(d3.purgeableBytes == nil && d3.availableBytes == 400 * giB)

        // Omitting .storage past maxGap marks cached storage stale.
        let sStale = engine.sample(at: 25 * sec, capabilities: [.coreFast])
        #expect(sStale.storage?.status.freshness == .stale)

        engine.resetStorageBaselines()
        #expect(engine.sample(at: 26 * sec, capabilities: [.coreFast]).storage == nil)

        // clearPurgeableCache() drops only the purgeable estimate while preserving live space.
        let clearEngine = TelemetryEngine(probe: Trace([
            RawSystemSample(cpuTicks: [tick(0, 0, 0)], perfLevels: [], memory: memory(), network: nil, storage: RawStorageStats(devices: [ssd0], space: sp1)),
        ]), maxSampleGapSeconds: 10)
        let withP = clearEngine.sample(at: 1 * sec, capabilities: [.coreFast, .storage, .storagePurgeable])
        #expect(withP.storage?.purgeableBytes == 40 * giB)
        clearEngine.clearPurgeableCache()
        let afterClear = clearEngine.sample(at: 2 * sec, capabilities: [.coreFast])
        #expect(afterClear.storage?.purgeableBytes == nil && afterClear.storage?.freeBytes == 400 * giB && afterClear.storage?.availableBytes == 400 * giB)
    }

    @Test func legacyProcessSnapshotDecodesWithoutDiskFields() throws {
        let legacyJSON = """
        {
          "deniedCount": 2,
          "isBaseline": false,
          "observedCount": 1,
          "otherCpuPercent": 4.5,
          "runaways": [],
          "status": { "freshness": "live", "updatedMonotonicNs": 1000 },
          "topCpu": [{
            "awakeAgeSeconds": 120,
            "cpuPercent": 45.0,
            "flag": "none",
            "footprintBytes": 1048576,
            "key": { "pid": 42, "startAbstime": 99 },
            "name": "worker",
            "observedHotSeconds": 0,
            "pkgWakeupsPerSec": 12.5
          }],
          "topMem": [],
          "topWakeups": [],
          "totalPkgWakeupsPerSec": 12.5
        }
        """
        let decoded = try JSONDecoder().decode(ProcessSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(decoded.topCpu.count == 1)
        #expect(decoded.topCpu[0].diskReadBytesPerSec == 0 && decoded.topCpu[0].diskWriteBytesPerSec == 0)
        #expect(decoded.topDisk.isEmpty)
    }

    @Test func processTopDiskFullScanRanking() {
        let sec: UInt64 = 1_000_000_000
        let f0: [Int32: ProcessReadResult] = [
            10: usage(100, 0, 500, diskRead: 0, diskWrite: 0),
            11: usage(100, 0, 400, diskRead: 1_000, diskWrite: 2_000),
            12: usage(100, 0, 10, diskRead: 5_000_000, diskWrite: 10_000_000),
        ]
        let f1: [Int32: ProcessReadResult] = [
            10: usage(100, 2 * sec, 500, diskRead: 0, diskWrite: 0), // top CPU & mem, 0 disk
            11: usage(100, 1 * sec, 400, diskRead: 1_000, diskWrite: 2_002_000), // 1 MB/s write
            12: usage(100, 0, 10, diskRead: 25_000_000, diskWrite: 30_000_000), // 10 MB/s read + 10 MB/s write (not in topCpu/topMem!)
        ]
        let trace = ProcessTrace([f0, f1])
        let sampler = ProcessSampler(probe: trace, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 10, topLimit: 2, selfPid: 999_999)
        let s0 = sampler.sample(at: 1 * sec, hostTicks: [])
        #expect(s0.topDisk.isEmpty)
        trace.advance()
        let s1 = sampler.sample(at: 3 * sec, hostTicks: [])
        #expect(s1.topDisk.map(\.key.pid) == [12, 11])
        #expect(s1.topDisk[0].name == "proc12")
        #expect(abs(s1.topDisk[0].diskReadBytesPerSec - 10_000_000) < 0.01)
        #expect(abs(s1.topDisk[0].diskWriteBytesPerSec - 10_000_000) < 0.01)
        #expect(abs(s1.topDisk[1].diskWriteBytesPerSec - 1_000_000) < 0.01)
    }

    @Test func hardenedFeedReaderSecurityChecks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("underlay-feed-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let feedsDir = root.appendingPathComponent("feeds", isDirectory: true)
        // Missing directory returns .missing
        #expect(HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "ai-quotas.json") == .missing)

        // Permissive 0755 directory is rejected
        try fm.createDirectory(at: feedsDir, withIntermediateDirectories: true)
        #expect(chmod(feedsDir.path, 0o755) == 0)
        let feedFile = feedsDir.appendingPathComponent("ai-quotas.json")
        try Data("{\"schemaVersion\":1}".utf8).write(to: feedFile)
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "ai-quotas.json") {
            // expected
        } else {
            Issue.record("Expected permissionDenied for 0755 feeds directory")
        }

        // Strict 0700 directory + 0600 file succeeds and fingerprint cache returns .unchanged
        #expect(chmod(feedsDir.path, 0o700) == 0)
        #expect(chmod(feedFile.path, 0o600) == 0)
        let first = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "ai-quotas.json")
        guard case .data(let payload, let fp) = first else {
            Issue.record("Expected data read from 0700 feeds dir"); return
        }
        #expect(payload == Data("{\"schemaVersion\":1}".utf8))
        #expect(HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "ai-quotas.json", previousFingerprint: fp) == .unchanged(fp))

        // Invalid filenames rejected
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "../escape.json") {} else {
            Issue.record("Expected path traversal rejection")
        }
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "sub/file.json") {} else {
            Issue.record("Expected slash rejection")
        }

        // Group-writable file rejected
        #expect(chmod(feedFile.path, 0o660) == 0)
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "ai-quotas.json") {} else {
            Issue.record("Expected group-writable rejection")
        }
        #expect(chmod(feedFile.path, 0o600) == 0)

        // Symlinked file rejected (O_NOFOLLOW)
        let outside = root.appendingPathComponent("outside.json")
        try Data("{}".utf8).write(to: outside)
        let symFile = feedsDir.appendingPathComponent("sym.json")
        try fm.createSymbolicLink(at: symFile, withDestinationURL: outside)
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "sym.json") {} else {
            Issue.record("Expected symlink file rejection")
        }

        // Symlinked directory rejected
        let symDir = root.appendingPathComponent("feeds-link")
        try fm.createSymbolicLink(at: symDir, withDestinationURL: feedsDir)
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: symDir.path, filename: "ai-quotas.json") {} else {
            Issue.record("Expected symlink dir rejection")
        }

        // Hardlinked file (nlink > 1) rejected
        let hardTarget = root.appendingPathComponent("hard.json")
        try Data("{}".utf8).write(to: hardTarget)
        let hardInDir = feedsDir.appendingPathComponent("hard.json")
        #expect(link(hardTarget.path, hardInDir.path) == 0)
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "hard.json") {} else {
            Issue.record("Expected hardlink rejection")
        }

        // FIFO (non-regular file) rejected without blocking (O_NONBLOCK)
        let fifo = feedsDir.appendingPathComponent("pipe.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        if case .permissionDenied = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "pipe.json") {} else {
            Issue.record("Expected FIFO rejection")
        }

        // > 64 KiB file rejected
        let bigFile = feedsDir.appendingPathComponent("big.json")
        try Data(repeating: 0x20, count: HardenedFeedReader.maxFeedBytes + 1).write(to: bigFile)
        #expect(chmod(bigFile.path, 0o600) == 0)
        #expect(HardenedFeedReader.read(directoryPath: feedsDir.path, filename: "big.json") == .tooLarge)
    }

    @Test func aiQuotaParsingPaceAndEngineStaleness() throws {
        let json = """
        {
          "schemaVersion": 1,
          "generatedAt": 1700000000,
          "ttlSeconds": 120,
          "todayCostUsd": 7.85,
          "todayTokens": 4100000,
          "cacheHitFraction": 0.82,
          "providers": [
            {
              "id": "claude",
              "name": "Claude\\nMax\\t",
              "window": "5h",
              "usedFraction": 0.72,
              "elapsedFraction": 0.45,
              "weeklyUsedFraction": 0.38,
              "resetAt": 1700003600,
              "status": "ok"
            },
            {
              "id": "codex",
              "name": "Codex Pro",
              "window": "5h",
              "usedFraction": 0.25,
              "elapsedFraction": 0.50,
              "resetLabel": "2h 30m",
              "status": "ok"
            },
            {
              "id": "credits",
              "name": "API Credits",
              "window": "30d",
              "usedFraction": 0.40,
              "remainingUsd": 28.40,
              "status": "ok"
            }
          ]
        }
        """
        let feed = try AIQuotaProbeLogic.parse(data: Data(json.utf8)).get()
        #expect(feed.providers.count == 3)
        #expect(feed.providers[0].name == "Claude Max")
        #expect(feed.ttlSeconds == 120)

        // Live snapshot at generatedAt + 60s -> Claude delta +0.27 (> 0.22) => .hot
        let live = AIQuotaProbeLogic.buildSnapshot(raw: .loaded(feed), monotonicNs: 1_000, wallUnixSeconds: 1_700_000_060)
        #expect(live.status.freshness == .live)
        #expect(live.burnState == .hot)
        #expect(live.hotProviderCount == 1)
        #expect(live.topProviderName == "Claude Max")
        #expect(abs((live.providers[0].paceDelta ?? 0) - 0.27) < 0.001)
        #expect(live.providers[0].paceLevel == .hot)
        #expect(live.providers[0].resetInSeconds == 3540)
        #expect(live.providers[1].paceLevel == .cool)
        #expect(live.providers[2].remainingUsd == 28.40)

        // Dynamic elapsedFraction derived from windowSeconds + resetAt when elapsedFraction is omitted
        let dynamicFeed = RawAIQuotaFeed(
            generatedAtUnixSeconds: 1_700_000_000,
            ttlSeconds: 300,
            providers: [
                RawAIQuotaProvider(id: "c", name: "Codex", window: "5h", usedFraction: 0.70, elapsedFraction: nil, windowSeconds: 18_000, resetAtUnixSeconds: 1_700_009_000)
            ]
        )
        let dynSnap = AIQuotaProbeLogic.buildSnapshot(raw: .loaded(dynamicFeed), monotonicNs: 1_500, wallUnixSeconds: 1_700_000_000)
        #expect(abs((dynSnap.providers[0].elapsedFraction ?? 0) - 0.50) < 0.001)
        #expect(abs((dynSnap.providers[0].paceDelta ?? 0) - 0.20) < 0.001)

        // Oversized timestamps are rejected/ignored safely without overflow
        let hugeGen = "{\"schemaVersion\":1,\"generatedAt\":1e30,\"providers\":[]}"
        if case .failure = AIQuotaProbeLogic.parse(data: Data(hugeGen.utf8)) {} else {
            Issue.record("Expected oversized generatedAt rejection")
        }
        let hugeReset = "{\"schemaVersion\":1,\"generatedAt\":1700000000,\"providers\":[{\"name\":\"A\",\"usedFraction\":0.5,\"resetAt\":1e30}]}"
        let parsedHugeReset = try AIQuotaProbeLogic.parse(data: Data(hugeReset.utf8)).get()
        #expect(parsedHugeReset.providers[0].resetAtUnixSeconds == nil)

        // Future-skewed timestamp marks feed stale with nil age (no "0s ago")
        let futureSnap = AIQuotaProbeLogic.buildSnapshot(raw: .loaded(feed), monotonicNs: 1_600, wallUnixSeconds: 1_699_999_000)
        #expect(futureSnap.burnState == .stale && futureSnap.feedAgeSeconds == nil)

        // Duplicate display names carry exact topProviderUsedFraction; past resetAt clears derived pace.
        let dupFeed = RawAIQuotaFeed(
            generatedAtUnixSeconds: 1_700_000_000,
            ttlSeconds: 300,
            providers: [
                RawAIQuotaProvider(id: "c1", name: "Claude Max", window: "7d", usedFraction: 0.20, elapsedFraction: nil, windowSeconds: 18_000, resetAtUnixSeconds: 1_699_999_000),
                RawAIQuotaProvider(id: "c2", name: "Claude Max", window: "5h", usedFraction: 0.96, elapsedFraction: 0.50),
            ]
        )
        let dupSnap = AIQuotaProbeLogic.buildSnapshot(raw: .loaded(dupFeed), monotonicNs: 1_700, wallUnixSeconds: 1_700_000_010)
        #expect(dupSnap.topProviderName == "Claude Max")
        #expect(dupSnap.topProviderUsedFraction == 0.96)
        #expect(dupSnap.providers[0].elapsedFraction == nil && dupSnap.providers[0].paceDelta == nil)

        // Stale snapshot at generatedAt + 200s (> ttl 120s) -> .stale
        let stale = AIQuotaProbeLogic.buildSnapshot(raw: .loaded(feed), monotonicNs: 2_000, wallUnixSeconds: 1_700_000_200)
        #expect(stale.status.freshness == .stale)
        #expect(stale.burnState == .stale)
        #expect(stale.feedAgeSeconds == 200)

        // TelemetryEngine caches lastRawAIQuotas and re-evaluates wall TTL between feed polls.
        let s0 = RawSystemSample(cpuTicks: [tick(1, 0, 9)], perfLevels: [], memory: memory(), network: nil, aiQuotas: .loaded(feed))
        let s1 = RawSystemSample(cpuTicks: [tick(2, 0, 18)], perfLevels: [], memory: memory(), network: nil, aiQuotas: nil)
        let engine = TelemetryEngine(probe: Trace([s0, s1]), maxSampleGapSeconds: 600)
        let t0 = engine.sample(at: 10_000_000_000, wallUnixSeconds: 1_700_000_060, capabilities: [.coreFast, .aiQuotas])
        #expect(t0.aiQuotas?.burnState == .hot)
        let t1 = engine.sample(at: 15_000_000_000, wallUnixSeconds: 1_700_000_200, capabilities: [.coreFast])
        #expect(t1.aiQuotas?.burnState == .stale)
        #expect(t1.aiQuotas?.status.freshness == .stale)
        engine.resetAIQuotasBaselines()
        let t2 = engine.sample(at: 20_000_000_000, wallUnixSeconds: 1_700_000_205, capabilities: [.coreFast])
        #expect(t2.aiQuotas == nil)
    }

    @Test func networkRouteClassificationSessionVolumeAndOptionalRTT() throws {
        let rttJSON = """
        {"schemaVersion":1,"generatedAt":1700000000,"ttlSeconds":60,"target":"1.1.1.1","rttMs":14.2,"jitterMs":1.8,"lossFraction":0.0}
        """
        let rttFeed = try NetworkRouteProbeLogic.parseRTTFeed(data: Data(rttJSON.utf8)).get()
        #expect(rttFeed.target == "1.1.1.1" && abs(rttFeed.rttMs - 14.2) < 0.001)

        // Reject oversized RTT timestamp and out-of-range rttMs
        if case .failure = NetworkRouteProbeLogic.parseRTTFeed(data: Data("{\"schemaVersion\":1,\"generatedAt\":1e30,\"rttMs\":10}".utf8)) {} else {
            Issue.record("Expected oversized RTT generatedAt rejection")
        }
        if case .failure = NetworkRouteProbeLogic.parseRTTFeed(data: Data("{\"schemaVersion\":1,\"generatedAt\":1700000000,\"rttMs\":99999}".utf8)) {} else {
            Issue.record("Expected out-of-range rttMs rejection")
        }

        // Tunnel classification: direct, tunnel, full, offline
        #expect(NetworkRouteProbeLogic.classifyTunnel(primaryName: nil, tunnels: []).mode == .offline)
        #expect(NetworkRouteProbeLogic.classifyTunnel(primaryName: "en0", tunnels: []).mode == .direct)
        let splitTunnel = RawNetworkTunnel(interfaceName: "utun4", serviceName: "Tailscale", hasIPv4: true, isPrimary: false)
        let splitRes = NetworkRouteProbeLogic.classifyTunnel(primaryName: "en0", tunnels: [splitTunnel])
        #expect(splitRes.mode == .tunnel && splitRes.active?.interfaceName == "utun4")
        let fullTunnel = RawNetworkTunnel(interfaceName: "utun5", serviceName: "WireGuard", hasIPv4: true, isPrimary: true)
        #expect(NetworkRouteProbeLogic.classifyTunnel(primaryName: "utun5", tunnels: [fullTunnel]).mode == .full)

        // Engine tracks session Rx/Tx volume, error rates, link degradation, and optional RTT history.
        let s0 = RawSystemSample(
            cpuTicks: [tick(1, 0, 9)], perfLevels: [], memory: memory(), network: net("en0", 1_000, 500),
            networkRoute: RawNetworkRouteStats(
                primary: RawNetworkInterfaceMeta(name: "en0", hardwareKind: "Wi-Fi", mtu: 1500, baudrateBitsPerSec: 1_000_000_000, rxBytes: 1_000, txBytes: 500, rxErrors: 0, txErrors: 0, rxDrops: 0),
                gateway: "192.168.1.1", dnsServers: ["1.1.1.1", "8.8.8.8"], hasProxy: false,
                tunnels: [splitTunnel], rttFeed: .loaded(rttFeed)
            )
        )
        let s1 = RawSystemSample(
            cpuTicks: [tick(2, 0, 18)], perfLevels: [], memory: memory(), network: net("en0", 6_000, 2_500),
            networkRoute: RawNetworkRouteStats(
                primary: RawNetworkInterfaceMeta(name: "en0", hardwareKind: "Wi-Fi", mtu: 1500, baudrateBitsPerSec: 1_000_000_000, rxBytes: 6_000, txBytes: 2_500, rxErrors: 5, txErrors: 0, rxDrops: 0),
                gateway: "192.168.1.1", dnsServers: ["1.1.1.1"], hasProxy: false,
                tunnels: [splitTunnel], rttFeed: .loaded(rttFeed)
            )
        )
        let s2 = RawSystemSample(
            cpuTicks: [tick(3, 0, 27)], perfLevels: [], memory: memory(), network: nil,
            networkRoute: RawNetworkRouteStats(primary: nil, gateway: nil, dnsServers: [], tunnels: [], rttFeed: .missing)
        )
        let engine = TelemetryEngine(probe: Trace([s0, s1, s2]), maxSampleGapSeconds: 60)
        let r0 = engine.sample(at: 1_000_000_000, wallUnixSeconds: 1_700_000_010, capabilities: [.coreFast, .network, .networkRoute])
        #expect(r0.networkRoute?.linkState == .online)
        #expect(r0.networkRoute?.tunnelMode == .tunnel)
        #expect(r0.networkRoute?.isErrorBaseline == true)
        #expect(r0.networkRoute?.rttFreshness == .live && r0.networkRoute?.rttMs == 14.2)
        #expect(engine.netRttHistory.count == 1)

        let r1 = engine.sample(at: 2_000_000_000, wallUnixSeconds: 1_700_000_120, capabilities: [.coreFast, .network, .networkRoute])
        #expect(r1.networkRoute?.isErrorBaseline == false)
        #expect(abs((r1.networkRoute?.errorsPerSec ?? 0) - 5.0) < 0.01)
        #expect(r1.networkRoute?.linkState == .degraded)
        #expect(r1.networkRoute?.sessionRxBytes == 5_000 && r1.networkRoute?.sessionTxBytes == 2_000)
        #expect(r1.networkRoute?.rttFreshness == .stale)

        let r2 = engine.sample(at: 3_000_000_000, wallUnixSeconds: 1_700_000_121, capabilities: [.coreFast, .network, .networkRoute])
        #expect(r2.networkRoute?.linkState == .offline)
        #expect(r2.networkRoute?.tunnelMode == .offline)
        #expect(r2.networkRoute?.hardwareKind == "--")

        // Offline -> online flap within TTL does not duplicate unchanged RTT point in netRttHistory
        let flapEngine = TelemetryEngine(probe: Trace([s0, s2, s0]), maxSampleGapSeconds: 60)
        _ = flapEngine.sample(at: 1_000_000_000, wallUnixSeconds: 1_700_000_010, capabilities: [.coreFast, .networkRoute])
        _ = flapEngine.sample(at: 2_000_000_000, wallUnixSeconds: 1_700_000_012, capabilities: [.coreFast, .networkRoute])
        _ = flapEngine.sample(at: 3_000_000_000, wallUnixSeconds: 1_700_000_014, capabilities: [.coreFast, .networkRoute])
        #expect(flapEngine.netRttHistory.count == 1)
    }

    @Test func codingAgentArgvBoundaryClassificationAndStates() {
        // Synthetic KERN_PROCARGS2 buffer matching exact XNU 8-byte alignment:
        // "/usr/local/bin/node" is 19 bytes -> +5 NULs pads to 24 bytes (aligned to 8 relative to offset 4)
        var rawBytes: [UInt8] = []
        var argc: Int32 = 2
        withUnsafeBytes(of: &argc) { rawBytes.append(contentsOf: $0) }
        rawBytes.append(contentsOf: "/usr/local/bin/node".utf8)
        rawBytes.append(contentsOf: [0, 0, 0, 0, 0])
        rawBytes.append(contentsOf: "node".utf8); rawBytes.append(0)
        rawBytes.append(contentsOf: "/opt/homebrew/lib/node_modules/@mariozechner/pi-coding-agent/bin/pi.js".utf8); rawBytes.append(0)
        rawBytes.append(contentsOf: "API_KEY=super-secret-envp-must-never-be-read".utf8); rawBytes.append(0)

        let argv = CodingAgentProbeLogic.parseArgvPrefix(from: rawBytes, maxArgs: 4)
        #expect(argv == ["node", "/opt/homebrew/lib/node_modules/@mariozechner/pi-coding-agent/bin/pi.js"])
        #expect(!argv.joined(separator: " ").contains("super-secret"))
        #expect(CodingAgentProbeLogic.classifyWrapped(argvPrefix: argv) == .pi)
        #expect(CodingAgentProbeLogic.classifyWrapped(argvPrefix: ["claude"]) == .claude) // process.title rewrite
        #expect(CodingAgentProbeLogic.classifyWrapped(argvPrefix: ["node", "server.js"]) == nil)
        #expect(CodingAgentProbeLogic.classifyWrapped(argvPrefix: ["node", "/Users/alice/src/codex/scripts/build.js"]) == nil)

        // Short-run empty argv[0]: "/bin/node" (9 bytes -> 7 NULs align to 16) + empty argv[0] (1 NUL = 8 total)
        // and "/usr/local/bin/node" (19 bytes -> 5 NULs align to 24) + empty argv[0] (1 NUL = 6 total): both rejected!
        var shortEmptyArgv0: [UInt8] = []
        var argc2: Int32 = 2
        withUnsafeBytes(of: &argc2) { shortEmptyArgv0.append(contentsOf: $0) }
        shortEmptyArgv0.append(contentsOf: "/usr/local/bin/node".utf8)
        shortEmptyArgv0.append(contentsOf: [0, 0, 0, 0, 0]) // exact 5-byte alignment padding to offset 28
        shortEmptyArgv0.append(0)                          // empty argv[0] (total 6 NULs <= 8!)
        shortEmptyArgv0.append(contentsOf: "script.js".utf8); shortEmptyArgv0.append(0)
        shortEmptyArgv0.append(contentsOf: "SECRET_ENV=never".utf8); shortEmptyArgv0.append(0)
        #expect(CodingAgentProbeLogic.parseArgvPrefix(from: shortEmptyArgv0, maxArgs: 4).isEmpty)

        var zeroedArg1: [UInt8] = []
        withUnsafeBytes(of: &argc2) { zeroedArg1.append(contentsOf: $0) }
        zeroedArg1.append(contentsOf: "/usr/local/bin/node".utf8)
        zeroedArg1.append(contentsOf: [0, 0, 0, 0, 0])
        zeroedArg1.append(contentsOf: "node".utf8); zeroedArg1.append(0)
        zeroedArg1.append(0) // zeroed argv[1]
        zeroedArg1.append(contentsOf: "SECRET_ENV=never".utf8); zeroedArg1.append(0)
        let parsedZeroed = CodingAgentProbeLogic.parseArgvPrefix(from: zeroedArg1, maxArgs: 4)
        #expect(parsedZeroed == ["node"])
        #expect(!parsedZeroed.joined(separator: " ").contains("SECRET_ENV"))

        #expect(CodingAgentProbeLogic.classifyDirect(processName: "claude") == .claude)
        #expect(CodingAgentProbeLogic.classifyDirect(processName: "Claude", executablePath: "/usr/local/bin/Claude") == .claude)
        #expect(CodingAgentProbeLogic.classifyDirect(processName: ".claude-wrapped") == .claude)
        #expect(CodingAgentProbeLogic.classifyDirect(processName: "Claude", executablePath: "/Applications/Claude.app/Contents/MacOS/Claude") == nil)
        #expect(CodingAgentProbeLogic.classifyDirect(processName: "codex", executablePath: "/Applications/Codex.app/Contents/Resources/codex") == nil)
        #expect(CodingAgentProbeLogic.classifyDirect(processName: "agy") == .agy)
        #expect(CodingAgentProbeLogic.classifyDirect(processName: "codex") == .codex)

        #expect(CodingAgentProbeLogic.worktreeLabel(from: "/Users/alice/Developer/cbzehner/underlay") == "underlay")
        #expect(CodingAgentProbeLogic.worktreeLabel(from: "/Users/alice/workspaces/app/wt-auth") == "app/wt-auth")
        #expect(CodingAgentProbeLogic.worktreeLabel(from: "/Users/alice") == "~")
        #expect(CodingAgentProbeLogic.worktreeLabel(from: nil) == "--")

        final class AgentTrace: ProcessProbe {
            var frames: [[Int32: ProcessReadResult]]
            var idx = 0
            var names: [Int32: String]
            var argvs: [Int32: [String]]
            var cwds: [Int32: String]
            var ppids: [Int32: Int32]
            var uids: [Int32: uid_t]
            var uidCalls: [Int32: Int] = [:]
            var argvCalls: [Int32: Int] = [:]
            var cwdCalls: [Int32: Int] = [:]
            init(frames: [[Int32: ProcessReadResult]], names: [Int32: String], argvs: [Int32: [String]], cwds: [Int32: String], ppids: [Int32: Int32], uids: [Int32: uid_t]) {
                self.frames = frames; self.names = names; self.argvs = argvs; self.cwds = cwds; self.ppids = ppids; self.uids = uids
            }
            func listPIDs() -> [Int32] { Array(frames[min(idx, frames.count - 1)].keys) }
            func readUsage(pid: Int32) -> ProcessReadResult { frames[min(idx, frames.count - 1)][pid] ?? .exited }
            func name(pid: Int32) -> String? { names[pid] }
            func argvPrefix(pid: Int32, maxArgs: Int) -> [String] { argvCalls[pid, default: 0] += 1; return Array((argvs[pid] ?? []).prefix(maxArgs)) }
            func workingDirectoryPath(pid: Int32) -> String? { cwdCalls[pid, default: 0] += 1; return cwds[pid] }
            func parentPid(pid: Int32) -> Int32? { ppids[pid] }
            func ownerUID(pid: Int32) -> uid_t? { uidCalls[pid, default: 0] += 1; return uids[pid] }
            func currentAbsoluteTime() -> UInt64 { 10_000_000_000 }
        }

        let sec: UInt64 = 1_000_000_000
        let f0: [Int32: ProcessReadResult] = [
            100: usage(10, 0, 300_000_000), // claude (direct)
            199: usage(10, 0, 40_000_000),  // node .../codex.js wrapper parent of 200 (collapsed!)
            200: usage(10, 0, 200_000_000), // native codex child of 199, has busy child 201
            201: usage(10, 0, 50_000_000),  // swift-test child of 200
            300: usage(10, 0, 100_000_000), // other user's claude (must be skipped!)
            301: usage(10, 0, 80_000_000),  // unknown ownerUID (nil) claude (must be skipped!)
            400: usage(10, 0, 10_000_000),  // zsh that later execs into codex!
        ]
        let f1: [Int32: ProcessReadResult] = [
            100: usage(10, 200_000_000, 300_000_000), // 10% CPU over 2s -> THINKING (.active)
            199: usage(10, 0, 40_000_000),            // wrapper parent (collapsed!)
            200: usage(10, 0, 200_000_000),           // 0% CPU itself, child 201 busy -> RUNNING (.running)
            201: usage(10, 1_000_000_000, 50_000_000),// 50% CPU child
            300: usage(10, 500_000_000, 100_000_000), // other UID
            301: usage(10, 500_000_000, 80_000_000),  // unknown UID
            400: usage(10, 0, 10_000_000),            // still zsh
        ]
        let f2: [Int32: ProcessReadResult] = [
            100: usage(10, 200_000_000, 300_000_000), // cooled to 0% within 120s -> WAITING
            199: usage(10, 0, 40_000_000),
            200: usage(10, 0, 200_000_000),           // child stopped -> WAITING
            201: usage(10, 1_000_000_000, 50_000_000),
            300: usage(10, 500_000_000, 100_000_000),
            301: usage(10, 500_000_000, 80_000_000),
            400: usage(10, 0, 10_000_000),            // exec'd into codex (same PID + startAbstime!)
        ]
        let probe = AgentTrace(
            frames: [f0, f1, f2],
            names: [100: "claude", 199: "node", 200: "codex", 201: "swift-test", 300: "claude", 301: "claude", 400: "zsh"],
            argvs: [199: ["node", "/usr/local/lib/node_modules/@openai/codex/bin/codex.js"]],
            cwds: [100: "/Users/alice/Developer/cbzehner/underlay", 199: "/Users/alice/workspaces/app/wt-auth", 200: "/Users/alice/workspaces/app/wt-auth", 301: "/Users/other/secret", 400: "/Users/alice/Developer/cbzehner/underlay"],
            ppids: [200: 199, 201: 200],
            uids: [100: 501, 199: 501, 200: 501, 201: 501, 300: 0, 400: 501] // 301 intentionally absent -> nil
        )
        let sampler = ProcessSampler(probe: probe, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 60, topLimit: 16, selfPid: 999_999, effectiveUID: 501)
        let s0 = sampler.sampleWithAgents(at: 1 * sec, hostTicks: [], includeCodingAgents: true)
        #expect(s0.codingAgents?.fleetState == .sampling)
        probe.idx = 1
        let s1 = sampler.sampleWithAgents(at: 3 * sec, hostTicks: [], includeCodingAgents: true)
        #expect(s1.codingAgents?.totalAgentCount == 2) // PID 199 wrapper collapsed, PID 300 & 301 excluded!
        #expect(probe.argvCalls[301, default: 0] == 0 && probe.cwdCalls[301, default: 0] == 0)
        #expect(s1.codingAgents?.fleetState == .active)
        #expect(s1.codingAgents?.agents[0].key.pid == 200 && s1.codingAgents?.agents[0].agent == .codex && s1.codingAgents?.agents[0].state == .running && s1.codingAgents?.agents[0].worktree == "app/wt-auth")
        #expect(s1.codingAgents?.agents[1].agent == .claude && s1.codingAgents?.agents[1].state == .active && s1.codingAgents?.agents[1].worktree == "underlay")

        // PID 400 execs from zsh -> codex while retaining the same ProcessKey
        probe.names[400] = "codex"
        probe.idx = 2
        let s2 = sampler.sampleWithAgents(at: 13 * sec, hostTicks: [], includeCodingAgents: true)
        #expect(s2.codingAgents?.totalAgentCount == 3)
        #expect(s2.codingAgents?.fleetState == .waiting)
        #expect(s2.codingAgents?.waitingCount == 2)
        // UID lookup cached across all 3 ticks for every process (including non-agent & foreign-UID).
        #expect(probe.uidCalls[400] == 1 && probe.uidCalls[300] == 1 && probe.uidCalls[301] == 1)

        // Native-to-native same-kind spawn keeps both rows; script-runtime late process.title rewrite detected on retry
        final class FollowupTrace: ProcessProbe {
            var argvs: [Int32: [String]] = [500: ["node", "launcher.js"]]
            func listPIDs() -> [Int32] { [10, 11, 500] }
            func readUsage(pid: Int32) -> ProcessReadResult { .usage(RawProcessUsage(startAbstime: 1, userTime: 0, systemTime: 0, footprintBytes: 50_000_000)) }
            func name(pid: Int32) -> String? { pid == 500 ? "node" : "codex" }
            func argvPrefix(pid: Int32, maxArgs: Int) -> [String] { Array((argvs[pid] ?? []).prefix(maxArgs)) }
            func parentPid(pid: Int32) -> Int32? { pid == 11 ? 10 : 1 }
            func ownerUID(pid: Int32) -> uid_t? { 501 }
            func currentAbsoluteTime() -> UInt64 { 10_000_000_000 }
        }
        let fProbe = FollowupTrace()
        let fSampler = ProcessSampler(probe: fProbe, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 120, topLimit: 16, selfPid: 999_999, effectiveUID: 501)
        _ = fSampler.sampleWithAgents(at: 1 * sec, hostTicks: [], includeCodingAgents: true)
        let n1 = fSampler.sampleWithAgents(at: 5 * sec, hostTicks: [], includeCodingAgents: true)
        #expect(n1.codingAgents?.totalAgentCount == 2) // native codex parent 10 + child 11 BOTH counted!
        // Unknown-cwd (nil) processes stay separate per PID so unrelated sessions never merge
        #expect(n1.codingAgents?.agents.count == 2)
        fProbe.argvs[500] = ["claude"]
        let n2 = fSampler.sampleWithAgents(at: 40 * sec, hostTicks: [], includeCodingAgents: true)
        #expect(n2.codingAgents?.totalAgentCount == 3) // PID 500 detected after 30s bounded retry!

        // Explicit full-CWD grouping test:
        // - Same (agent, fullCwd) merges CPU & footprint and preserves highest severity state
        // - Different fullCwds sharing the same leaf folder name ("api") stay separate rows
        // - Unknown cwd (nil) stays separate per PID
        let gEntries: [(row: CodingAgentRow, rawCwd: String?)] = [
            (CodingAgentRow(key: ProcessKey(pid: 10, startAbstime: 1), agent: .agy, worktree: "api", state: .idle, cpuPercent: 0.2, footprintBytes: 100_000_000), "/projects/client-a/api"),
            (CodingAgentRow(key: ProcessKey(pid: 11, startAbstime: 1), agent: .agy, worktree: "api", state: .active, cpuPercent: 18.5, footprintBytes: 250_000_000), "/projects/client-a/api"),
            (CodingAgentRow(key: ProcessKey(pid: 12, startAbstime: 1), agent: .agy, worktree: "api", state: .idle, cpuPercent: 0.3, footprintBytes: 150_000_000), "/projects/client-b/api"),
            (CodingAgentRow(key: ProcessKey(pid: 13, startAbstime: 1), agent: .agy, worktree: "--", state: .idle, cpuPercent: 0.0, footprintBytes: 80_000_000), nil),
            (CodingAgentRow(key: ProcessKey(pid: 14, startAbstime: 1), agent: .agy, worktree: "--", state: .idle, cpuPercent: 0.0, footprintBytes: 70_000_000), nil),
        ]
        let gSnap = CodingAgentProbeLogic.summarizeFleet(
            entries: gEntries, displayLimit: 16,
            processStatus: DomainStatus(freshness: .live, updatedMonotonicNs: 100),
            isBaseline: false
        )
        #expect(gSnap.totalAgentCount == 5 && gSnap.activeCount == 1)
        #expect(gSnap.agents.count == 4)
        #expect(gSnap.agents[0].displayAgent == "agy x2" && gSnap.agents[0].worktree == "api")
        #expect(gSnap.agents[0].state == .active && abs(gSnap.agents[0].cpuPercent - 18.7) < 0.001)
        #expect(gSnap.agents[0].footprintBytes == 350_000_000 && gSnap.agents[0].key.pid == 11)
        #expect(gSnap.agents[1].displayAgent == "agy" && gSnap.agents[1].worktree == "api" && gSnap.agents[1].instanceCount == 1 && gSnap.agents[1].key.pid == 12)
        #expect(gSnap.agents[2].worktree == "--" && gSnap.agents[2].instanceCount == 1)
        #expect(gSnap.agents[3].worktree == "--" && gSnap.agents[3].instanceCount == 1)

        // Convenience overloads without full rawCwd keep distinct PIDs separate even when leaf worktree names match
        let noCwdRows = [
            CodingAgentRow(key: ProcessKey(pid: 20, startAbstime: 1), agent: .claude, worktree: "api", state: .active, cpuPercent: 12.0, footprintBytes: 100_000_000),
            CodingAgentRow(key: ProcessKey(pid: 21, startAbstime: 1), agent: .claude, worktree: "api", state: .idle, cpuPercent: 0.5, footprintBytes: 90_000_000),
        ]
        let noCwdSnap = CodingAgentProbeLogic.summarizeFleet(
            agents: noCwdRows, displayLimit: 16,
            processStatus: DomainStatus(freshness: .live, updatedMonotonicNs: 100),
            isBaseline: false
        )
        #expect(noCwdSnap.totalAgentCount == 2 && noCwdSnap.agents.count == 2)
        #expect(CodingAgentProbeLogic.groupAgentRows(noCwdRows).count == 2)
    }

    @Test func devPulseGroupingAndOptionalFeedParsing() throws {
        #expect(DevPulseProbeLogic.classifyDirectToolchain(processName: "swift-frontend") == "swift-frontend")
        #expect(DevPulseProbeLogic.classifyDirectToolchain(processName: ".cargo-wrapped") == "cargo")
        #expect(DevPulseProbeLogic.classifyWrappedToolchain(argvPrefix: ["node", "/repo/node_modules/typescript/bin/tsc", "--watch"]) == "tsc")
        #expect(DevPulseProbeLogic.classifyWrappedToolchain(argvPrefix: ["node", "server.js"]) == nil)

        let feedJSON = """
        {"schemaVersion":1,"generatedAt":1700000000,"ttlSeconds":120,"containerRuntime":"OrbStack","runningContainers":3,"containerMemBytes":1181116006,"worktreeCount":4,"dirtyWorktreeCount":2}
        """
        let feed = try DevPulseProbeLogic.parseFeed(data: Data(feedJSON.utf8)).get()
        #expect(feed.containerRuntime == "OrbStack" && feed.runningContainers == 3 && feed.dirtyWorktreeCount == 2)

        final class BuildTrace: ProcessProbe {
            var idx = 0
            func listPIDs() -> [Int32] { [10, 11, 12, 13] }
            func readUsage(pid: Int32) -> ProcessReadResult {
                let cpuNs: UInt64 = idx == 0 ? 0 : ((pid == 12 || pid == 13) ? 200_000_000 : 1_800_000_000)
                let memBytes: UInt64 = pid == 13 ? 120_000_000 : 100_000_000
                return .usage(RawProcessUsage(startAbstime: 100, userTime: cpuNs, systemTime: 0, footprintBytes: memBytes))
            }
            func name(pid: Int32) -> String? { (pid == 12 || pid == 13) ? "node" : "swift-frontend" }
            func argvPrefix(pid: Int32, maxArgs: Int) -> [String] { (pid == 12 || pid == 13) ? ["node", "/repo/node_modules/typescript/bin/tsc"] : [] }
            func workingDirectoryPath(pid: Int32) -> String? {
                if pid == 12 { return "/work/client  a/web" }
                if pid == 13 { return "/work/client a/web" }
                return "/Users/alice/Developer/cbzehner/underlay"
            }
            func ownerUID(pid: Int32) -> uid_t? { 501 }
            func currentAbsoluteTime() -> UInt64 { 60_000_000_100 }
        }
        let sec: UInt64 = 1_000_000_000
        let bProbe = BuildTrace()
        let sampler = ProcessSampler(probe: bProbe, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 60, topLimit: 16, selfPid: 999_999, effectiveUID: 501)
        _ = sampler.sampleWithExtras(at: 1 * sec, hostTicks: [], includeCodingAgents: false, includeDevBuilds: true)
        bProbe.idx = 1
        let res = sampler.sampleWithExtras(at: 3 * sec, hostTicks: [], includeCodingAgents: false, includeDevBuilds: true)
        let builds = try #require(res.groupedBuilds)
        // Two swift-frontend workers in same cwd merge into 1 row; two tsc processes in /work/client-a/web vs /work/client-b/web stay separate!
        #expect(builds.count == 3)
        #expect(builds[0].toolchain == "swift-frontend" && builds[0].workerCount == 2 && builds[0].displayToolchain == "swift-frontend x2" && builds[0].state == .hot)
        #expect(builds[1].toolchain == "tsc" && builds[1].workerCount == 1 && builds[1].repo == "web" && builds[1].state == .running)
        #expect(builds[2].toolchain == "tsc" && builds[2].workerCount == 1 && builds[2].repo == "web" && builds[2].state == .running)
        // Deterministic raw-cwd tiebreak puts "/work/client  a/web" (100M) before "/work/client a/web" (120M)
        #expect(builds[1].footprintBytes == 100_000_000 && builds[2].footprintBytes == 120_000_000)

        let snap = DevPulseProbeLogic.summarize(
            groupedBuilds: builds, displayLimit: 16, processStatus: res.processes.status, isBaseline: false,
            feedSample: .loaded(feed), wallUnixSeconds: 1_700_000_030
        )
        #expect(snap.buildState == .hot && snap.totalBuildJobs == 4)
        #expect(snap.feedFreshness == .live && snap.runningContainers == 3 && snap.dirtyWorktreeCount == 2)

        // Expired dev-pulse.json suppresses stale container/worktree counts while keeping live builds
        let staleFeedSnap = DevPulseProbeLogic.summarize(
            groupedBuilds: builds, displayLimit: 16, processStatus: res.processes.status, isBaseline: false,
            feedSample: .loaded(feed), wallUnixSeconds: 1_700_000_300
        )
        #expect(staleFeedSnap.feedFreshness == .stale && staleFeedSnap.runningContainers == nil && staleFeedSnap.buildState == .hot)

        // TelemetryEngine re-checks dev-pulse.json expiry on intervening core-only ticks
        let eProbe = Trace([
            RawSystemSample(cpuTicks: [tick(1, 0, 9)], perfLevels: [], memory: memory(), network: nil, devPulseFeed: .loaded(feed)),
            RawSystemSample(cpuTicks: [tick(2, 0, 18)], perfLevels: [], memory: memory(), network: nil, devPulseFeed: .loaded(feed)),
            RawSystemSample(cpuTicks: [tick(3, 0, 27)], perfLevels: [], memory: memory(), network: nil, devPulseFeed: nil),
        ])
        let eng = TelemetryEngine(probe: eProbe, maxSampleGapSeconds: 600, processSampler: ProcessSampler(probe: bProbe, timebaseNumer: 1, timebaseDenom: 1, maxSampleGapSeconds: 600, topLimit: 16, selfPid: 999_999, effectiveUID: 501))
        _ = eng.sample(at: 1 * sec, wallUnixSeconds: 1_700_000_005, capabilities: [.coreFast, .devPulse])
        let liveTick = eng.sample(at: 3 * sec, wallUnixSeconds: 1_700_000_115, capabilities: [.coreFast, .devPulse])
        #expect(liveTick.devPulse?.feedFreshness == .live && liveTick.devPulse?.runningContainers == 3)
        let expiredTick = eng.sample(at: 10 * sec, wallUnixSeconds: 1_700_000_125, capabilities: [.coreFast])
        #expect(expiredTick.devPulse?.feedFreshness == .stale && expiredTick.devPulse?.runningContainers == nil)
    }

    @Test func devPortsClassificationDeduplicationAndLiveLoopbackListener() throws {
        // IPv4 bind classification
        var v4Loop = in_addr(s_addr: UInt32(0x7F000001).bigEndian)
        #expect(SocketProbeLogic.classifyIPv4Bind(v4Loop) == ("127.0.0.1", false))
        v4Loop = in_addr(s_addr: 0)
        #expect(SocketProbeLogic.classifyIPv4Bind(v4Loop) == ("0.0.0.0", true))
        let v4Lan = in_addr(s_addr: UInt32(0xC0A8010A).bigEndian)
        #expect(SocketProbeLogic.classifyIPv4Bind(v4Lan) == ("192.168.1.10", true))

        // IPv6 bind classification: ::, ::1, ::ffff:127.0.0.1
        var v6Any = in6_addr()
        #expect(SocketProbeLogic.classifyIPv6Bind(v6Any) == ("::", true))
        v6Any.__u6_addr.__u6_addr8.15 = 1
        #expect(SocketProbeLogic.classifyIPv6Bind(v6Any) == ("::1", false))
        var v6Mapped = in6_addr()
        v6Mapped.__u6_addr.__u6_addr8.10 = 0xFF; v6Mapped.__u6_addr.__u6_addr8.11 = 0xFF
        v6Mapped.__u6_addr.__u6_addr8.12 = 127; v6Mapped.__u6_addr.__u6_addr8.15 = 1
        #expect(SocketProbeLogic.classifyIPv6Bind(v6Mapped) == ("127.0.0.1", false))

        // Dual-stack deduplication + sort order: LAN-exposed first, then dev ports (<49152) before ephemeral IPC (>=49152)
        let raw = RawSocketScan(listeners: [
            RawListeningSocket(pid: 15, processName: "agy", port: 51605, bindAddress: "127.0.0.1", isIPv6: false, isLanExposed: false, clientCount: 1, footprintBytes: 200_000_000),
            RawListeningSocket(pid: 20, processName: "vite", port: 5173, bindAddress: "127.0.0.1", isIPv6: false, isLanExposed: false, clientCount: 2, footprintBytes: 120_000_000),
            RawListeningSocket(pid: 20, processName: "vite", port: 5173, bindAddress: "::1", isIPv6: true, isLanExposed: false, clientCount: 2, footprintBytes: 120_000_000),
            RawListeningSocket(pid: 30, processName: "caddy", port: 8080, bindAddress: "127.0.0.1", isIPv6: false, isLanExposed: false, clientCount: 1, footprintBytes: 40_000_000),
            RawListeningSocket(pid: 30, processName: "caddy", port: 8080, bindAddress: "::", isIPv6: true, isLanExposed: true, clientCount: 3, footprintBytes: 40_000_000),
            RawListeningSocket(pid: 40, processName: "relay", port: 52000, bindAddress: "0.0.0.0", isIPv6: false, isLanExposed: true, clientCount: 0, footprintBytes: 20_000_000),
        ], inspectedProcessCount: 4, truncated: false)
        let snap = SocketProbeLogic.buildSnapshot(raw: raw, monotonicNs: 1_000)
        #expect(snap.state == .exposed)
        #expect(snap.totalListenerCount == 4)
        #expect(snap.lanExposedCount == 2)
        #expect(snap.totalClientCount == 6)
        #expect(snap.listeners[0].port == 8080 && snap.listeners[0].bindLabel == ":: LAN" && snap.listeners[0].isLanExposed)
        #expect(snap.listeners[1].port == 52000 && snap.listeners[1].bindLabel == "0.0.0.0 LAN" && snap.listeners[1].isLanExposed)
        #expect(snap.listeners[2].port == 5173 && snap.listeners[2].bindLabel == "127.0.0.1" && !snap.listeners[2].isLanExposed)
        #expect(snap.listeners[3].port == 51605 && snap.listeners[3].processName == "agy" && !snap.listeners[3].isLanExposed)

        // Full-length IPv6 address must not be truncated
        var v6Full = in6_addr()
        let fullHex = "2001:db8:85a3:1234:5678:8a2e:370:7334"
        #expect(inet_pton(AF_INET6, fullHex, &v6Full) == 1)
        #expect(SocketProbeLogic.classifyIPv6Bind(v6Full) == (fullHex, true))

        // End-to-end live check: bind an ephemeral 127.0.0.1 TCP listener in this process and verify DarwinSocketProbe finds it!
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(fd >= 0)
        defer { if fd >= 0 { Darwin.close(fd) } }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(fd, 1) == 0)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &boundLen) }
        }
        let port = UInt16(bigEndian: boundAddr.sin_port)
        #expect(port > 0)

        // End-to-end live check for XNU AF_INET6 socket bound to ::ffff:127.0.0.1 (sets INI_IPV4 only)
        let fd6 = Darwin.socket(AF_INET6, SOCK_STREAM, 0)
        #expect(fd6 >= 0)
        defer { if fd6 >= 0 { Darwin.close(fd6) } }
        var v6Only: Int32 = 0
        _ = setsockopt(fd6, IPPROTO_IPV6, IPV6_V6ONLY, &v6Only, socklen_t(MemoryLayout<Int32>.size))
        var addr6 = sockaddr_in6()
        addr6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr6.sin6_family = sa_family_t(AF_INET6)
        addr6.sin6_port = 0
        #expect(inet_pton(AF_INET6, "::ffff:127.0.0.1", &addr6.sin6_addr) == 1)
        let bind6RC = withUnsafePointer(to: &addr6) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd6, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        #expect(bind6RC == 0)
        #expect(Darwin.listen(fd6, 1) == 0)
        var boundAddr6 = sockaddr_in6()
        var boundLen6 = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr6) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd6, $0, &boundLen6) }
        }
        let port6 = UInt16(bigEndian: boundAddr6.sin6_port)
        #expect(port6 > 0)

        let scan = DarwinSocketProbe().readListeningSockets()
        let me = getpid()
        let found = scan.listeners.first { $0.pid == me && $0.port == port }
        #expect(found != nil)
        #expect(found?.isLanExposed == false)
        #expect(found?.bindAddress == "127.0.0.1")

        let found6 = scan.listeners.first { $0.pid == me && $0.port == port6 }
        #expect(found6 != nil)
        #expect(found6?.isLanExposed == false)
        #expect(found6?.bindAddress == "127.0.0.1")
        #expect(found6?.isIPv6 == false)

        // Truncated scan with no LAN exposure reports .partial rather than .clear/.local; exposed still wins.
        let truncEmpty = SocketProbeLogic.buildSnapshot(raw: RawSocketScan(listeners: [], truncated: true), monotonicNs: 2_000)
        #expect(truncEmpty.state == .partial && truncEmpty.truncated)
        let truncLocal = SocketProbeLogic.buildSnapshot(
            raw: RawSocketScan(listeners: [
                RawListeningSocket(pid: 1, processName: "vite", port: 5173, bindAddress: "127.0.0.1", isLanExposed: false),
            ], truncated: true),
            monotonicNs: 2_000
        )
        #expect(truncLocal.state == .partial)
        let truncExposed = SocketProbeLogic.buildSnapshot(
            raw: RawSocketScan(listeners: [
                RawListeningSocket(pid: 1, processName: "caddy", port: 8080, bindAddress: "0.0.0.0", isLanExposed: true),
            ], truncated: true),
            monotonicNs: 2_000
        )
        #expect(truncExposed.state == .exposed)
    }

    @Test func egressAtlasClassificationGeoIPAndDeduplication() throws {
        // Static CIDR table must remain strictly sorted and non-overlapping for O(log N) binary search
        #expect(EgressAtlasProbeLogic.isPrefixTableSortedAndDisjoint)

        // Private / loopback / CGNAT / link-local / doc / multicast IPv4 addresses are excluded
        for priv in ["0.0.0.0", "10.0.0.1", "127.0.0.1", "100.64.0.1", "100.100.100.100", "169.254.1.1", "172.16.0.1", "192.168.1.1", "198.51.100.1", "224.0.0.1"] {
            var a = in_addr()
            #expect(inet_pton(AF_INET, priv, &a) == 1)
            #expect(EgressAtlasProbeLogic.classifyPublicIPv4(a) == nil)
        }

        // Public IPv4 GeoIP classification (zero DNS)
        func checkV4(_ ip: String, _ expected: EgressRegion) {
            var a = in_addr()
            #expect(inet_pton(AF_INET, ip, &a) == 1)
            let res = EgressAtlasProbeLogic.classifyPublicIPv4(a)
            #expect(res?.address == ip)
            #expect(res?.region == expected)
        }
        checkV4("1.1.1.1", .anycast)
        checkV4("8.8.8.8", .anycast)
        checkV4("17.253.144.10", .usWest)
        checkV4("140.82.114.4", .usEast)
        checkV4("160.79.104.10", .usEast)
        checkV4("142.250.190.46", .usWest)
        checkV4("54.72.10.5", .euWest)
        checkV4("3.64.10.5", .euCentral)
        checkV4("52.192.10.5", .apEast)
        checkV4("177.10.10.10", .saEast)
        checkV4("41.10.10.10", .africa)

        // IPv6 filtering (loopback, ULA, link-local, doc excluded; mapped IPv4 delegated; global unicast resolved)
        for priv6 in ["::", "::1", "fe80::1", "fc00::1", "fd12:3456::1", "ff02::1", "2001:db8::1", "::ffff:127.0.0.1", "::ffff:10.0.0.5"] {
            var a6 = in6_addr()
            #expect(inet_pton(AF_INET6, priv6, &a6) == 1)
            #expect(EgressAtlasProbeLogic.classifyPublicIPv6(a6) == nil)
        }
        var mappedPub = in6_addr()
        #expect(inet_pton(AF_INET6, "::ffff:1.1.1.1", &mappedPub) == 1)
        let mappedRes = EgressAtlasProbeLogic.classifyPublicIPv6(mappedPub)
        #expect(mappedRes?.address == "1.1.1.1" && mappedRes?.isIPv6 == false && mappedRes?.region == .anycast)

        var cf6 = in6_addr()
        #expect(inet_pton(AF_INET6, "2606:4700:4700::1111", &cf6) == 1)
        let cfRes = EgressAtlasProbeLogic.classifyPublicIPv6(cf6)
        #expect(cfRes?.isIPv6 == true && cfRes?.region == .anycast)

        var eu6 = in6_addr()
        #expect(inet_pton(AF_INET6, "2a00:1450:4001::1", &eu6) == 1)
        #expect(EgressAtlasProbeLogic.classifyPublicIPv6(eu6)?.region == .euCentral)

        // Port anomaly rules: standard TCP & high UDP (QUIC/WireGuard) are nominal; non-standard TCP & odd low UDP flag anomaly
        #expect(!EgressAtlasProbeLogic.isUnusualPort(port: 443, transport: .tcp))
        #expect(!EgressAtlasProbeLogic.isUnusualPort(port: 22, transport: .tcp))
        #expect(EgressAtlasProbeLogic.isUnusualPort(port: 4444, transport: .tcp))
        #expect(!EgressAtlasProbeLogic.isUnusualPort(port: 443, transport: .udp))
        #expect(!EgressAtlasProbeLogic.isUnusualPort(port: 41641, transport: .udp))
        #expect(EgressAtlasProbeLogic.isUnusualPort(port: 69, transport: .udp))

        // Snapshot deduplication, sorting (anomaly first, then flowCount desc), and state logic
        let raw = RawSocketScan(egressFlows: [
            RawEgressFlow(pid: 100, processName: "Safari", remoteAddress: "142.250.190.46", remotePort: 443, transport: .tcp, region: .usWest),
            RawEgressFlow(pid: 101, processName: "Safari", remoteAddress: "142.250.190.46", remotePort: 443, transport: .tcp, region: .usWest),
            RawEgressFlow(pid: 200, processName: "curl", remoteAddress: "140.82.114.4", remotePort: 4444, transport: .tcp, region: .usEast),
            RawEgressFlow(pid: 300, processName: "tailscaled", remoteAddress: "54.72.10.5", remotePort: 41641, transport: .udp, region: .euWest),
        ], inspectedProcessCount: 3, truncated: false)
        let snap = EgressAtlasProbeLogic.buildSnapshot(raw: raw, monotonicNs: 5_000)
        #expect(snap.state == .anomaly)
        #expect(snap.totalFlowCount == 4)
        #expect(snap.uniqueEndpointCount == 3)
        #expect(snap.regionCount == 3)
        #expect(snap.anomalyCount == 1)
        #expect(snap.flows.count == 3)
        #expect(snap.flows[0].processName == "curl" && snap.flows[0].isAnomalous)
        #expect(snap.flows[1].processName == "Safari" && snap.flows[1].flowCount == 2 && !snap.flows[1].isAnomalous)

        // Truncated scan with no anomaly reports .partial (not .clear / .nominal)
        let truncEmpty = EgressAtlasProbeLogic.buildSnapshot(raw: RawSocketScan(egressFlows: [], truncated: true), monotonicNs: 6_000)
        #expect(truncEmpty.state == .partial && truncEmpty.truncated)

        // NAT64 64:ff9b::/96 delegates to public IPv4 lookup
        var nat64 = in6_addr()
        #expect(inet_pton(AF_INET6, "64:ff9b::1.1.1.1", &nat64) == 1)
        let nat64Res = EgressAtlasProbeLogic.classifyPublicIPv6(nat64)
        #expect(nat64Res?.address == "1.1.1.1" && nat64Res?.isIPv6 == false && nat64Res?.region == .anycast)

        // Accepted inbound TCP client (including cross-PID parent-listener / child-worker handoff) is excluded,
        // while an outbound TCP connection to remote port 53000 from an ephemeral local port is retained and flagged.
        let inboundSamePid = RawEgressFlow(pid: 400, processName: "caddy", remoteAddress: "140.82.114.4", remotePort: 53000, transport: .tcp, region: .usEast)
        let inboundChildWorker = RawEgressFlow(pid: 401, processName: "worker", remoteAddress: "140.82.114.5", remotePort: 53001, transport: .tcp, region: .usEast)
        let outboundFlow = RawEgressFlow(pid: 401, processName: "worker", remoteAddress: "140.82.114.4", remotePort: 53000, transport: .tcp, region: .usEast)
        let filtered = SocketProbeLogic.filterAcceptedInboundTCP(
            candidates: [
                (localPort: 8080, flow: inboundSamePid),
                (localPort: 8080, flow: inboundChildWorker),
                (localPort: 54123, flow: outboundFlow),
            ],
            listeningPorts: [8080]
        )
        #expect(filtered.count == 1 && filtered[0].pid == 401 && filtered[0].remotePort == 53000)
        let inboundOnlySnap = EgressAtlasProbeLogic.buildSnapshot(
            raw: RawSocketScan(egressFlows: SocketProbeLogic.filterAcceptedInboundTCP(
                candidates: [(localPort: 8080, flow: inboundSamePid), (localPort: 8080, flow: inboundChildWorker)],
                listeningPorts: [8080]
            )),
            monotonicNs: 7_000
        )
        #expect(inboundOnlySnap.state == .clear && inboundOnlySnap.anomalyCount == 0)
        let outboundSnap = EgressAtlasProbeLogic.buildSnapshot(raw: RawSocketScan(egressFlows: filtered), monotonicNs: 7_000)
        #expect(outboundSnap.state == .anomaly && outboundSnap.anomalyCount == 1)

        // Anycast coordinates stay visually distinct from US-West so beacons don't overlap on the map
        let anyCoords = EgressRegion.anycast.coordinates
        let westCoords = EgressRegion.usWest.coordinates
        #expect(abs(anyCoords.lon - westCoords.lon) > 20.0)

        // Full-scan region summaries include regions beyond the 16-row table displayLimit
        var manyFlows: [RawEgressFlow] = []
        for idx in 1...16 {
            for _ in 0..<2 {
                manyFlows.append(RawEgressFlow(pid: 500, processName: "app\(idx)", remoteAddress: "142.250.190.\(idx)", remotePort: 443, transport: .tcp, region: .usWest))
            }
        }
        manyFlows.append(RawEgressFlow(pid: 600, processName: "zz-sync", remoteAddress: "3.64.10.5", remotePort: 443, transport: .tcp, region: .euCentral))
        let cappedSnap = EgressAtlasProbeLogic.buildSnapshot(raw: RawSocketScan(egressFlows: manyFlows), displayLimit: 16, monotonicNs: 8_000)
        #expect(cappedSnap.flows.count == 16)
        #expect(cappedSnap.regionCount == 2)
        #expect(cappedSnap.regions.count == 2)
        #expect(cappedSnap.regions.first { $0.region == .usWest }?.flowCount == 32)
        #expect(cappedSnap.regions.first { $0.region == .euCentral }?.flowCount == 1)
    }

    @Test func agentEventFeedParsingMergingAndHardening() throws {
        let now = 1_796_845_000.0
        let rawJSON = """
        {
          "schemaVersion": 1,
          "generatedAt": \(now),
          "sessions": [
            {
              "sessionId": "s-claude-1",
              "agent": "claude",
              "pid": 4100,
              "startAbstime": 9001,
              "worktree": "/Users/dev/work/underlay/",
              "state": "waiting_approval",
              "toolName": "Bash",
              "summary": "Approve Bash\\nrm -rf build",
              "updatedAt": \(now - 5),
              "ttlSeconds": 600
            },
            {
              "sessionId": "s-codex-cwd",
              "agent": "codex",
              "worktree": "/Users/dev/work/api",
              "state": "tool",
              "toolName": "Edit",
              "updatedAt": \(now - 2),
              "ttlSeconds": 600
            },
            {
              "sessionId": "s-dead-pid",
              "agent": "claude",
              "pid": 9999,
              "startAbstime": 7777,
              "worktree": "/Users/dev/work/gone",
              "state": "waiting_approval",
              "updatedAt": \(now - 1),
              "ttlSeconds": 600
            },
            {
              "sessionId": "s-done",
              "agent": "pi",
              "state": "done",
              "updatedAt": \(now - 1),
              "ttlSeconds": 600
            },
            {
              "sessionId": "s-remote",
              "agent": "agy",
              "worktree": "/remote/workspace/core",
              "state": "waiting_input",
              "summary": "Waiting for reply",
              "updatedAt": \(now - 3),
              "ttlSeconds": 600
            },
            {
              "sessionId": "s-expired",
              "agent": "codex",
              "state": "error",
              "updatedAt": \(now - 900),
              "ttlSeconds": 60
            }
          ]
        }
        """
        let parsed = CodingAgentProbeLogic.parseAgentEventFeed(data: Data(rawJSON.utf8))
        guard case .success(let feed) = parsed else {
            Issue.record("Expected valid agent event feed")
            return
        }
        #expect(feed.sessions.count == 6)
        #expect(feed.sessions[0].worktree == "/Users/dev/work/underlay")
        #expect(feed.sessions[0].summary == "Approve Bash rm -rf build")

        // Reject invalid schemaVersion
        let badVer = Data("{\"schemaVersion\":2,\"generatedAt\":\(now),\"sessions\":[]}".utf8)
        if case .success = CodingAgentProbeLogic.parseAgentEventFeed(data: badVer) {
            Issue.record("Expected schemaVersion 2 rejection")
        }

        // Evaluate TTL & done filtering
        let evaluated = CodingAgentProbeLogic.evaluateAgentEventFeed(sample: .loaded(feed), wallUnixSeconds: now)
        #expect(evaluated.freshness == .live)
        #expect(evaluated.sessions.map(\.sessionId).sorted() == ["s-claude-1", "s-codex-cwd", "s-dead-pid", "s-remote"])
        let initial = CodingAgentProbeLogic.notableHookStates(sample: .loaded(feed), wallUnixSeconds: now)
        #expect(initial == ["s-claude-1": .waitingApproval, "s-dead-pid": .waitingApproval, "s-remote": .waitingInput])
        var changed = feed
        changed.sessions[1].state = .thinking
        changed.sessions[0].updatedAtUnixSeconds = now
        #expect(CodingAgentProbeLogic.notableHookStates(sample: .loaded(changed), wallUnixSeconds: now) == initial)
        changed.sessions[0].state = .idle
        #expect(CodingAgentProbeLogic.notableHookStates(sample: .loaded(changed), wallUnixSeconds: now) != initial)
        changed.sessions[0].state = .error
        #expect(CodingAgentProbeLogic.notableHookStates(sample: .loaded(changed), wallUnixSeconds: now) != initial)
        #expect(CodingAgentProbeLogic.notableHookStates(sample: .missing, wallUnixSeconds: now).isEmpty)

        // Merge with Tier-1 processes:
        // - PID 4100 matches exact pid+startAbstime -> upgraded to .hook + .approval
        // - PID 4200 matches (codex, /Users/dev/work/api) -> upgraded to .hook + .running (TOOL)
        // - PID 9999 is not in livePids -> ignored (no ghost row)
        // - s-remote has no PID -> added as honest PID-less hook row
        let tier1Claude = CodingAgentRow(
            key: ProcessKey(pid: 4100, startAbstime: 9001),
            agent: .claude,
            worktree: "underlay",
            state: .idle,
            cpuPercent: 12.0,
            footprintBytes: 250 * 1_048_576,
            worktreePath: "/Users/dev/work/underlay"
        )
        let tier1Codex = CodingAgentRow(
            key: ProcessKey(pid: 4200, startAbstime: 9002),
            agent: .codex,
            worktree: "api",
            state: .waiting,
            cpuPercent: 8.0,
            footprintBytes: 180 * 1_048_576,
            worktreePath: "/Users/dev/work/api"
        )
        let snap = CodingAgentProbeLogic.summarizeFleet(
            entries: [
                (row: tier1Claude, rawCwd: "/Users/dev/work/underlay"),
                (row: tier1Codex, rawCwd: "/Users/dev/work/api"),
            ],
            processStatus: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000),
            isBaseline: false,
            hookFeedSample: .loaded(feed),
            wallUnixSeconds: now,
            liveProcessStartTimes: [4100: 9001, 4200: 9002]
        )
        #expect(snap.fleetState == .approval)
        #expect(snap.approvalCount == 1)
        #expect(snap.hookVerifiedCount == 3)
        #expect(snap.totalAgentCount == 3)
        #expect(snap.feedFreshness == .live)
        #expect(snap.agents.first?.agent == .claude)
        #expect(snap.agents.first?.state == .approval)
        #expect(snap.agents.first?.source == .hook)
        #expect(snap.agents.first?.hookToolName == "Bash")
        #expect(snap.agents.first?.footprintBytes == 250 * 1_048_576)
        let codexRow = try #require(snap.agents.first { $0.agent == .codex })
        #expect(codexRow.source == .hook)
        #expect(codexRow.displayPillLabel == "TOOL")
        #expect(codexRow.hookToolName == "Edit")
        #expect(snap.agents.contains { $0.sessionId == "s-dead-pid" } == false)
        let remoteRow = try #require(snap.agents.first { $0.sessionId == "s-remote" })
        #expect(remoteRow.key.pid == 0 && remoteRow.state == .input && remoteRow.source == .hook)

        // Recycled PID with mismatched startAbstime must not be upgraded or create a ghost row
        let recycled = CodingAgentRow(
            key: ProcessKey(pid: 4100, startAbstime: 11111),
            agent: .claude,
            worktree: "other",
            state: .idle,
            cpuPercent: 0.5,
            footprintBytes: 100 * 1_048_576,
            worktreePath: "/Users/dev/work/other"
        )
        let recycledMerged = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(row: recycled, rawCwd: "/Users/dev/work/other")],
            hookSessions: [feed.sessions[0]],
            wallUnixSeconds: now,
            liveProcessStartTimes: [4100: 11111]
        )
        #expect(recycledMerged.count == 1)
        #expect(recycledMerged.first?.row.source == .heuristic)

        // Recycled PID even when same worktree must still reject startAbstime mismatch
        let recycledSameWorktree = CodingAgentRow(
            key: ProcessKey(pid: 4100, startAbstime: 22222),
            agent: .claude,
            worktree: "underlay",
            state: .idle,
            cpuPercent: 0.5,
            footprintBytes: 100 * 1_048_576,
            worktreePath: "/Users/dev/work/underlay"
        )
        let recycledSameMerged = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(row: recycledSameWorktree, rawCwd: "/Users/dev/work/underlay")],
            hookSessions: [feed.sessions[0]],
            wallUnixSeconds: now,
            liveProcessStartTimes: [4100: 22222]
        )
        #expect(recycledSameMerged.count == 1)
        #expect(recycledSameMerged.first?.row.source == .heuristic)

        // Baseline tick with only a dead-PID hook entry must filter it out and report .sampling (no ghost alert)
        let deadOnlyFeed = RawAgentEventFeed(generatedAtUnixSeconds: now, sessions: [feed.sessions[2]])
        let baselineDeadSnap = CodingAgentProbeLogic.summarizeFleet(
            entries: [(row: tier1Codex, rawCwd: "/Users/dev/work/api")],
            processStatus: DomainStatus(freshness: .baseline, updatedMonotonicNs: 10_000),
            isBaseline: true,
            hookFeedSample: .loaded(deadOnlyFeed),
            wallUnixSeconds: now,
            liveProcessStartTimes: [4200: 9002]
        )
        #expect(baselineDeadSnap.fleetState == .sampling && baselineDeadSnap.agents.isEmpty)

        // Baseline tick with a live-PID hook entry keeps BOTH the hooked agent and other live agents
        let liveOnlyFeed = RawAgentEventFeed(generatedAtUnixSeconds: now, sessions: [feed.sessions[0]])
        let baselineLiveSnap = CodingAgentProbeLogic.summarizeFleet(
            entries: [
                (row: tier1Claude, rawCwd: "/Users/dev/work/underlay"),
                (row: tier1Codex, rawCwd: "/Users/dev/work/api"),
            ],
            processStatus: DomainStatus(freshness: .baseline, updatedMonotonicNs: 10_000),
            isBaseline: true,
            hookFeedSample: .loaded(liveOnlyFeed),
            wallUnixSeconds: now,
            liveProcessStartTimes: [4100: 9001, 4200: 9002]
        )
        #expect(baselineLiveSnap.fleetState == .approval)
        #expect(baselineLiveSnap.totalAgentCount == 2)
        #expect(baselineLiveSnap.hookVerifiedCount == 1)

        // Two PID-less hook sessions in the same worktree must not overwrite each other during worktree matching
        let twoSameWtFeed = RawAgentEventFeed(generatedAtUnixSeconds: now, sessions: [
            RawAgentEventEntry(sessionId: "p-approval", agent: .claude, worktree: "/Users/dev/shared", state: .waitingApproval, toolName: "Bash", updatedAtUnixSeconds: now - 1),
            RawAgentEventEntry(sessionId: "p-idle", agent: .claude, worktree: "/Users/dev/shared", state: .idle, updatedAtUnixSeconds: now - 2),
        ])
        let twoSameWtSnap = CodingAgentProbeLogic.summarizeFleet(
            entries: [],
            processStatus: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000),
            isBaseline: false,
            hookFeedSample: .loaded(twoSameWtFeed),
            wallUnixSeconds: now,
            liveProcessStartTimes: [:]
        )
        #expect(twoSameWtSnap.fleetState == .approval)
        #expect(twoSameWtSnap.approvalCount == 1)
        #expect(twoSameWtSnap.totalAgentCount == 2)
        #expect(twoSameWtSnap.agents.first?.state == .approval)
        #expect(twoSameWtSnap.agents.first?.instanceCount == 2)

        // Backward-compatible decoding of legacy Phase 2/3 snapshots without Phase 4 fields
        let legacyRowJSON = """
        {"key":{"pid":55,"startAbstime":10},"agent":"claude","worktree":"repo","state":"active","cpuPercent":15,"footprintBytes":1024,"awakeAgeSeconds":5,"instanceCount":1}
        """
        let decodedLegacyRow = try JSONDecoder().decode(CodingAgentRow.self, from: Data(legacyRowJSON.utf8))
        #expect(decodedLegacyRow.source == .heuristic && decodedLegacyRow.hookToolName == nil)

        let legacyBuildJSON = """
        {"toolchain":"cargo","repo":"service","workerCount":2,"state":"running","cpuPercent":80,"footprintBytes":4096,"elapsedSeconds":12}
        """
        let decodedLegacyBuild = try JSONDecoder().decode(DevBuildRow.self, from: Data(legacyBuildJSON.utf8))
        #expect(decodedLegacyBuild.groupKey == nil && decodedLegacyBuild.toolchain == "cargo")

        // DarwinAgentEventFeedProbe respects 0700/0600 hardening
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("underlay-agent-feed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmpDir.path)
        let feedURL = tmpDir.appendingPathComponent(DarwinAgentEventFeedProbe.feedFilename)
        try Data(rawJSON.utf8).write(to: feedURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: feedURL.path)
        let probe = DarwinAgentEventFeedProbe(directoryURL: tmpDir)
        guard case .loaded(let loadedFeed) = probe.readRawAgentEventFeed() else {
            Issue.record("Expected hardened probe to load valid agent-events.json")
            return
        }
        #expect(loadedFeed.sessions.count == 6)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpDir.path)
        guard case .permissionDenied = probe.readRawAgentEventFeed() else {
            Issue.record("Expected 0755 feeds directory to be rejected")
            return
        }
    }

    @Test func codingAgentHookMergePassOrderingAndGroupingHonesty() throws {
        let now = 1_765_240_500.0
        let repoPath = "/Users/dev/work/shared"

        // 1. Exact PID hook must reserve its process before PID-less worktree hooks run,
        // so a lower-severity PID match does not overwrite a higher-severity PID-less worktree match
        // AND a PID-less worktree match cannot steal a row that has an exact PID hook.
        let pidRow = CodingAgentRow(
            key: ProcessKey(pid: 5100, startAbstime: 7001),
            agent: .claude, worktree: "shared", state: .idle,
            cpuPercent: 1.0, footprintBytes: 120 * 1_048_576, worktreePath: repoPath
        )
        let otherRow = CodingAgentRow(
            key: ProcessKey(pid: 5200, startAbstime: 7002),
            agent: .claude, worktree: "shared", state: .idle,
            cpuPercent: 1.0, footprintBytes: 110 * 1_048_576, worktreePath: repoPath
        )
        let pidIdleHook = RawAgentEventEntry(
            sessionId: "s-pid-idle", agent: .claude, pid: 5100, startAbstime: 7001,
            worktree: repoPath, state: .idle, updatedAtUnixSeconds: now - 1
        )
        let worktreeApprovalHook = RawAgentEventEntry(
            sessionId: "s-wt-approval", agent: .claude, pid: nil, startAbstime: nil,
            worktree: repoPath, state: .waitingApproval, toolName: "Bash", summary: "Approve Bash",
            updatedAtUnixSeconds: now - 2
        )
        let mergedTwo = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(pidRow, repoPath), (otherRow, repoPath)],
            hookSessions: [pidIdleHook, worktreeApprovalHook],
            wallUnixSeconds: now,
            liveProcessStartTimes: [5100: 7001, 5200: 7002]
        )
        #expect(mergedTwo.count == 2)
        let row5100 = try #require(mergedTwo.first { $0.row.key.pid == 5100 }?.row)
        let row5200 = try #require(mergedTwo.first { $0.row.key.pid == 5200 }?.row)
        #expect(row5100.state == .idle && row5100.sessionId == "s-pid-idle")
        #expect(row5200.state == .approval && row5200.sessionId == "s-wt-approval")

        // When only PID 5100 exists, its exact PID hook owns PID 5100 and the PID-less approval hook
        // stays intact as a separate synthetic hook row instead of being overwritten by the lower-severity PID hook.
        let mergedOne = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(pidRow, repoPath)],
            hookSessions: [pidIdleHook, worktreeApprovalHook],
            wallUnixSeconds: now,
            liveProcessStartTimes: [5100: 7001]
        )
        #expect(mergedOne.count == 2)
        #expect(mergedOne.contains { $0.row.sessionId == "s-wt-approval" && $0.row.state == .approval })
        #expect(mergedOne.contains { $0.row.key.pid == 5100 && $0.row.sessionId == "s-pid-idle" })

        // 2. Tier-1 actively burning CPU overrides a stale `.waitingInput` hook (>15s old) so Codex
        // starting a new turn after `agent-turn-complete` does not stay pinned on INPUT.
        let activeCodex = CodingAgentRow(
            key: ProcessKey(pid: 6100, startAbstime: 8001),
            agent: .codex, worktree: "app", state: .active,
            cpuPercent: 45.0, footprintBytes: 220 * 1_048_576, worktreePath: "/Users/dev/work/app"
        )
        let staleTurnComplete = RawAgentEventEntry(
            sessionId: "codex-turn-1", agent: .codex, pid: 6100, startAbstime: 8001,
            worktree: "/Users/dev/work/app", state: .waitingInput, summary: "Turn complete",
            updatedAtUnixSeconds: now - 30
        )
        let activeOverride = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(activeCodex, "/Users/dev/work/app")],
            hookSessions: [staleTurnComplete],
            wallUnixSeconds: now,
            liveProcessStartTimes: [6100: 8001]
        )
        #expect(activeOverride.count == 1)
        #expect(activeOverride[0].row.state == .active)
        #expect(activeOverride[0].row.source == .heuristic)
        #expect(activeOverride[0].row.hookSummary == nil)

        var tool = staleTurnComplete
        tool.sessionId = "new-turn"
        tool.state = .tool
        tool.updatedAtUnixSeconds = now - 1
        for hooks in [[staleTurnComplete, tool], [tool, staleTurnComplete]] {
            let rows = CodingAgentProbeLogic.mergeHookEvents(
                entries: [(activeCodex, activeCodex.worktreePath)], hookSessions: hooks, wallUnixSeconds: now
            )
            #expect(rows.count == 1)
            #expect(rows.first?.row.sessionId == "new-turn")
            #expect(rows.first?.row.state == .running)
        }
        // If the process probe cannot read cwd, the accepted session owns the path too.
        var anonymous = activeCodex
        anonymous.worktree = "--"
        anonymous.worktreePath = nil
        var moved = tool
        moved.worktree = "/work/current"
        let movedRows = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(anonymous, nil)], hookSessions: [staleTurnComplete, moved], wallUnixSeconds: now
        )
        #expect(movedRows.first?.row.worktree == "current")
        #expect(movedRows.first?.row.worktreePath == moved.worktree)
        #expect(movedRows.first?.rawCwd == moved.worktree)
        var wrongAgent = tool
        wrongAgent.agent = .claude
        let rejected = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(activeCodex, activeCodex.worktreePath)], hookSessions: [wrongAgent], wallUnixSeconds: now
        )
        #expect(rejected.first?.row == activeCodex)

        var boundary = staleTurnComplete
        boundary.updatedAtUnixSeconds = now - 15
        let fresh = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(activeCodex, activeCodex.worktreePath)], hookSessions: [boundary], wallUnixSeconds: now
        )
        #expect(fresh.first?.row.state == .input)

        // Fresh `.waitingInput` hook (<= 15s) or idle process still honors the hook `.input` state.
        let idleCodex = CodingAgentRow(
            key: ProcessKey(pid: 6100, startAbstime: 8001),
            agent: .codex, worktree: "app", state: .waiting,
            cpuPercent: 0.4, footprintBytes: 220 * 1_048_576, worktreePath: "/Users/dev/work/app"
        )
        let idleHonored = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(idleCodex, "/Users/dev/work/app")],
            hookSessions: [staleTurnComplete],
            wallUnixSeconds: now,
            liveProcessStartTimes: [6100: 8001]
        )
        #expect(idleHonored[0].row.state == .input && idleHonored[0].row.source == .hook)
        var otherCodex = idleCodex
        otherCodex.key = ProcessKey(pid: 6101, startAbstime: 8002)
        var sharedTurn = staleTurnComplete
        sharedTurn.pid = nil
        sharedTurn.startAbstime = nil
        let shared = CodingAgentProbeLogic.mergeHookEvents(
            entries: [(activeCodex, activeCodex.worktreePath), (otherCodex, otherCodex.worktreePath)],
            hookSessions: [sharedTurn], wallUnixSeconds: now
        )
        #expect(shared.count == 2)
        #expect(shared.last?.row.sessionId == sharedTurn.sessionId)

        // 3. groupAgentRows must keep `.source`, `hookToolName`, `hookSummary`, and `sessionId`
        // strictly tied to the winning representative row.
        let stalledHeuristic = CodingAgentRow(
            key: ProcessKey(pid: 7100, startAbstime: 9101),
            agent: .claude, worktree: "shared", state: .stalled,
            cpuPercent: 99.0, footprintBytes: 400 * 1_048_576,
            source: .heuristic, worktreePath: repoPath
        )
        let idleHookSibling = CodingAgentRow(
            key: ProcessKey(pid: 7200, startAbstime: 9102),
            agent: .claude, worktree: "shared", state: .idle,
            cpuPercent: 0.2, footprintBytes: 100 * 1_048_576,
            source: .hook, hookToolName: "Read", hookSummary: "Finished", sessionId: "s-sibling",
            worktreePath: repoPath
        )
        let grouped = CodingAgentProbeLogic.groupAgentRows([
            (stalledHeuristic, repoPath),
            (idleHookSibling, repoPath),
        ])
        #expect(grouped.count == 1)
        #expect(grouped[0].state == .stalled)
        #expect(grouped[0].source == .heuristic)
        #expect(grouped[0].hookToolName == nil)
        #expect(grouped[0].hookSummary == nil)
        #expect(grouped[0].sessionId == nil)
        #expect(grouped[0].instanceCount == 2)
    }
}
