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
        let result = DarwinSystemProbe().readSample()
        #expect(result.memory.totalBytes > 0); #expect(result.memory.pageSize >= 4096); #expect(!result.cpuTicks.isEmpty)
        #expect(DarwinSystemProbe.monotonicContinuousNanoseconds() > 0)
    }
}
