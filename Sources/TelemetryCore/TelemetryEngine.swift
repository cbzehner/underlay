import Foundation

public final class TelemetryEngine {
    private let probe: SystemProbe
    private let processSampler: ProcessSampler?
    private var lastProcesses: ProcessSnapshot?
    private var lastPower: PowerSnapshot?
    private let maxGap: Double
    private let idleFloor: Double
    private var previousCPU: [CoreCPUTicks]?
    private var previousNetwork: (RawNetworkStats, UInt64)?
    public private(set) var cpuHistory: RingBuffer<Double>
    public private(set) var memoryHistory: RingBuffer<Double>
    public private(set) var netRxHistory: RingBuffer<Double>
    public private(set) var netTxHistory: RingBuffer<Double>
    public private(set) var powerWattsHistory: RingBuffer<Double>
    public private(set) var powerSystemWattsHistory: RingBuffer<Double>
    public private(set) var lastSnapshot: TelemetrySnapshot?
    public init(probe: SystemProbe, historyCapacity: Int = 120, maxSampleGapSeconds: Double = 60, networkIdleFloorBytesPerSec: Double = 1024, processSampler: ProcessSampler? = nil) {
        precondition(maxSampleGapSeconds.isFinite && maxSampleGapSeconds >= 0 && networkIdleFloorBytesPerSec.isFinite && networkIdleFloorBytesPerSec >= 0)
        self.probe = probe; self.processSampler = processSampler; maxGap = maxSampleGapSeconds; idleFloor = networkIdleFloorBytesPerSec
        cpuHistory = RingBuffer(capacity: historyCapacity); memoryHistory = RingBuffer(capacity: historyCapacity); netRxHistory = RingBuffer(capacity: historyCapacity); netTxHistory = RingBuffer(capacity: historyCapacity)
        powerWattsHistory = RingBuffer(capacity: historyCapacity); powerSystemWattsHistory = RingBuffer(capacity: historyCapacity)
    }
    public func sample(at monotonicNs: UInt64, wallUnixSeconds: Double? = nil) -> TelemetrySnapshot {
        sample(at: monotonicNs, wallUnixSeconds: wallUnixSeconds, capabilities: [.coreFast, .perCore, .network])
    }
    public func resetProcessBaselines() { processSampler?.reset(); lastProcesses = nil }
    public func resetPowerBaselines() { lastPower = nil }
    public func sample(
        at monotonicNs: UInt64, wallUnixSeconds: Double? = nil,
        capabilities: SampleCapabilities, isOnBattery: Bool = false
    ) -> TelemetrySnapshot {
        let raw = probe.readSample(capabilities: capabilities)
        if capabilities.contains(.processes), let processSampler {
            lastProcesses = processSampler.sample(at: monotonicNs, hostTicks: raw.cpuTicks, isOnBattery: isOnBattery)
        }
        var processes = lastProcesses
        if !capabilities.contains(.processes), var cached = processes,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            processes = cached
        }
        if capabilities.contains(.power) {
            if let rawPower = raw.power {
                let snap = PowerProbeLogic.buildSnapshot(raw: rawPower, monotonicNs: monotonicNs, wallUnixSeconds: wallUnixSeconds)
                lastPower = snap
                if let w = snap.batteryWatts { powerWattsHistory.append(w) }
                if let sw = snap.systemWatts { powerSystemWattsHistory.append(sw) }
            } else {
                lastPower = PowerSnapshot(
                    source: .unknown, hasBattery: false, isCharging: false, isCharged: false, isLowPowerMode: false,
                    thermalLevel: .nominal, sleepAssertions: [],
                    status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
                )
            }
        }
        var power = lastPower
        if !capabilities.contains(.power), var cached = power,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            power = cached
        }
        let sampleCPU = capabilities.contains(.coreFast) || capabilities.contains(.perCore)
        let cpu: CPUSnapshot
        if sampleCPU {
            var perCore = capabilities.contains(.perCore) ? [Double](repeating: 0, count: raw.cpuTicks.count) : []
            var user: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0
            if let previous = previousCPU, previous.count == raw.cpuTicks.count {
                for (index, pair) in zip(previous, raw.cpuTicks).enumerated() {
                    let (p, c) = pair
                    let u = UInt64(c.user &- p.user) + UInt64(c.nice &- p.nice)
                    let s = UInt64(c.system &- p.system), i = UInt64(c.idle &- p.idle)
                    let total = u + s + i
                    if capabilities.contains(.perCore), total > 0 { perCore[index] = Double(u + s) / Double(total) }
                    user += u; system += s; idle += i
                }
            }
            previousCPU = raw.cpuTicks
            let total = user + system + idle
            cpu = CPUSnapshot(totalBusy: total == 0 ? 0 : min(1, Double(user + system) / Double(total)), user: total == 0 ? 0 : Double(user) / Double(total), system: total == 0 ? 0 : Double(system) / Double(total), idle: total == 0 ? 1 : Double(idle) / Double(total), perCoreBusy: perCore, perfLevels: raw.perfLevels)
            cpuHistory.append(cpu.totalBusy)
        } else {
            cpu = lastSnapshot?.cpu ?? CPUSnapshot(totalBusy: 0, user: 0, system: 0, idle: 1, perCoreBusy: [], perfLevels: raw.perfLevels)
        }

        let memory: MemorySnapshot
        if capabilities.contains(.coreFast) {
            let m = raw.memory
            let app = (m.internalPages > m.purgeablePages ? m.internalPages - m.purgeablePages : 0) &* m.pageSize
            let wired = m.wiredPages &* m.pageSize, compressed = m.compressorPages &* m.pageSize
            let used = app &+ wired &+ compressed
            memory = MemorySnapshot(pressure: m.pressure, totalBytes: m.totalBytes, usedBytes: used, appBytes: app, wiredBytes: wired, compressedBytes: compressed, cachedFilesBytes: (m.externalPages &+ m.purgeablePages) &* m.pageSize, swapUsedBytes: m.swapUsedBytes, swapTotalBytes: m.swapTotalBytes, pageSize: m.pageSize, usedFraction: m.totalBytes == 0 ? 0 : min(1, max(0, Double(used) / Double(m.totalBytes))))
            memoryHistory.append(memory.usedFraction)
        } else {
            memory = lastSnapshot?.memory ?? MemorySnapshot(pressure: .unknown, totalBytes: raw.memory.totalBytes, usedBytes: 0, appBytes: 0, wiredBytes: 0, compressedBytes: 0, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: raw.memory.pageSize, usedFraction: 0)
        }

        var network: NetworkSnapshot
        if capabilities.contains(.network) {
            network = NetworkSnapshot(interfaceName: raw.network?.interfaceName ?? "none", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: true)
            if let current = raw.network {
                if let (previous, time) = previousNetwork, monotonicNs > time, previous.interfaceName == current.interfaceName, current.rxBytes >= previous.rxBytes, current.txBytes >= previous.txBytes {
                    let dt = Double(monotonicNs - time) / 1e9
                    if dt <= maxGap {
                        network.rxBytesPerSec = Double(current.rxBytes - previous.rxBytes) / dt
                        network.txBytesPerSec = Double(current.txBytes - previous.txBytes) / dt
                        network.isBaseline = false
                    }
                }
                previousNetwork = (current, monotonicNs)
            } else { previousNetwork = nil }
            netRxHistory.append(network.rxBytesPerSec)
            netTxHistory.append(network.txBytesPerSec)
        } else {
            network = lastSnapshot?.network ?? NetworkSnapshot(interfaceName: "none", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: true)
        }

        func kb(_ rate: Double) -> Int {
            guard rate >= idleFloor else { return 0 }
            let value = (rate / 1024).rounded()
            return value >= Double(Int.max) ? Int.max : Int(value)
        }
        let quantized = QuantizedTelemetry(cpuPercent: Int((cpu.totalBusy * 100).rounded()), memoryPercent: Int((memory.usedFraction * 100).rounded()), memoryPressure: memory.pressure, networkInterface: network.interfaceName, rxKBPerSec: kb(network.rxBytesPerSec), txKBPerSec: kb(network.txBytesPerSec))
        let snapshot = TelemetrySnapshot(
            monotonicNs: monotonicNs, wallUnixSeconds: wallUnixSeconds,
            cpu: cpu, memory: memory, network: network, quantized: quantized, host: raw.host,
            processes: processes, power: power
        )
        lastSnapshot = snapshot
        return snapshot
    }
}
