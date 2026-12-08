import Darwin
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
    func usage(_ start: UInt64, _ time: UInt64, _ memory: UInt64 = 1, wakeups: UInt64 = 0) -> ProcessReadResult {
        .usage(RawProcessUsage(startAbstime: start, userTime: time, systemTime: 0, footprintBytes: memory, pkgIdleWakeups: wakeups))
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
    }
}
