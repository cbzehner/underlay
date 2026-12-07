import Foundation

public struct PerfLevelInfo: Equatable, Codable, Sendable {
    public var name: String
    public var logicalCPUCount: Int
    public init(name: String, logicalCPUCount: Int) { self.name = name; self.logicalCPUCount = logicalCPUCount }
}
public struct CoreCPUTicks: Equatable, Codable, Sendable {
    public var user, system, idle, nice: UInt32
    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }
}
public enum MemoryPressureLevel: Int, Equatable, Codable, Sendable {
    case unknown = 0, normal = 1, warning = 2, critical = 4
    public var label: String {
        switch self { case .unknown: return "Unknown"; case .normal: return "Normal"; case .warning: return "Warning"; case .critical: return "Critical" }
    }
}
public struct RawMemoryStats: Equatable, Codable, Sendable {
    public var totalBytes, pageSize, activePages, inactivePages, wiredPages, freePages, speculativePages: UInt64
    public var internalPages, purgeablePages, externalPages, compressorPages, swapUsedBytes, swapTotalBytes: UInt64
    public var pressure: MemoryPressureLevel
    public init(totalBytes: UInt64, pageSize: UInt64, activePages: UInt64, inactivePages: UInt64, wiredPages: UInt64, freePages: UInt64, speculativePages: UInt64, internalPages: UInt64, purgeablePages: UInt64, externalPages: UInt64, compressorPages: UInt64, swapUsedBytes: UInt64, swapTotalBytes: UInt64, pressure: MemoryPressureLevel) {
        self.totalBytes = totalBytes; self.pageSize = pageSize; self.activePages = activePages; self.inactivePages = inactivePages; self.wiredPages = wiredPages; self.freePages = freePages; self.speculativePages = speculativePages; self.internalPages = internalPages; self.purgeablePages = purgeablePages; self.externalPages = externalPages; self.compressorPages = compressorPages; self.swapUsedBytes = swapUsedBytes; self.swapTotalBytes = swapTotalBytes; self.pressure = pressure
    }
}
public struct RawNetworkStats: Equatable, Codable, Sendable {
    public var interfaceName: String
    public var rxBytes, txBytes: UInt64
    public init(interfaceName: String, rxBytes: UInt64, txBytes: UInt64) { self.interfaceName = interfaceName; self.rxBytes = rxBytes; self.txBytes = txBytes }
}
public struct RawSystemSample: Equatable, Codable, Sendable {
    public var cpuTicks: [CoreCPUTicks]
    public var perfLevels: [PerfLevelInfo]
    public var memory: RawMemoryStats
    public var network: RawNetworkStats?
    public init(cpuTicks: [CoreCPUTicks], perfLevels: [PerfLevelInfo], memory: RawMemoryStats, network: RawNetworkStats?) { self.cpuTicks = cpuTicks; self.perfLevels = perfLevels; self.memory = memory; self.network = network }
}
public protocol SystemProbe { func readSample() -> RawSystemSample }
public struct CPUSnapshot: Equatable, Codable, Sendable {
    public var totalBusy, user, system, idle: Double
    public var perCoreBusy: [Double]
    public var perfLevels: [PerfLevelInfo]
    public init(totalBusy: Double, user: Double, system: Double, idle: Double, perCoreBusy: [Double], perfLevels: [PerfLevelInfo]) {
        self.totalBusy = totalBusy; self.user = user; self.system = system; self.idle = idle; self.perCoreBusy = perCoreBusy; self.perfLevels = perfLevels
    }
}
public struct MemorySnapshot: Equatable, Codable, Sendable {
    public var pressure: MemoryPressureLevel
    public var totalBytes, usedBytes, appBytes, wiredBytes, compressedBytes, cachedFilesBytes, swapUsedBytes, swapTotalBytes, pageSize: UInt64
    public var usedFraction: Double
    public init(pressure: MemoryPressureLevel, totalBytes: UInt64, usedBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64, cachedFilesBytes: UInt64, swapUsedBytes: UInt64, swapTotalBytes: UInt64, pageSize: UInt64, usedFraction: Double) {
        self.pressure = pressure; self.totalBytes = totalBytes; self.usedBytes = usedBytes; self.appBytes = appBytes; self.wiredBytes = wiredBytes; self.compressedBytes = compressedBytes; self.cachedFilesBytes = cachedFilesBytes; self.swapUsedBytes = swapUsedBytes; self.swapTotalBytes = swapTotalBytes; self.pageSize = pageSize; self.usedFraction = usedFraction
    }
}
public struct NetworkSnapshot: Equatable, Codable, Sendable {
    public var interfaceName: String
    public var rxBytesPerSec, txBytesPerSec: Double
    public var isBaseline: Bool
    public init(interfaceName: String, rxBytesPerSec: Double, txBytesPerSec: Double, isBaseline: Bool) {
        self.interfaceName = interfaceName; self.rxBytesPerSec = rxBytesPerSec; self.txBytesPerSec = txBytesPerSec; self.isBaseline = isBaseline
    }
}
public struct QuantizedTelemetry: Equatable, Codable, Sendable {
    public var cpuPercent, memoryPercent: Int
    public var memoryPressure: MemoryPressureLevel
    public var networkInterface: String
    public var rxKBPerSec, txKBPerSec: Int
    public init(cpuPercent: Int, memoryPercent: Int, memoryPressure: MemoryPressureLevel, networkInterface: String, rxKBPerSec: Int, txKBPerSec: Int) {
        self.cpuPercent = cpuPercent; self.memoryPercent = memoryPercent; self.memoryPressure = memoryPressure; self.networkInterface = networkInterface; self.rxKBPerSec = rxKBPerSec; self.txKBPerSec = txKBPerSec
    }
}
public struct TelemetrySnapshot: Equatable, Codable, Sendable {
    public var monotonicNs: UInt64
    public var cpu: CPUSnapshot
    public var memory: MemorySnapshot
    public var network: NetworkSnapshot
    public var quantized: QuantizedTelemetry
    public init(monotonicNs: UInt64, cpu: CPUSnapshot, memory: MemorySnapshot, network: NetworkSnapshot, quantized: QuantizedTelemetry) {
        self.monotonicNs = monotonicNs; self.cpu = cpu; self.memory = memory; self.network = network; self.quantized = quantized
    }
}
public struct RingBuffer<Element> {
    private var storage: [Element?]
    private var start = 0
    public let capacity: Int
    public private(set) var count = 0
    public var isEmpty: Bool { count == 0 }
    public init(capacity: Int) { precondition(capacity >= 1); self.capacity = capacity; storage = Array(repeating: nil, count: capacity) }
    public mutating func append(_ element: Element) {
        if count < capacity { storage[(start + count) % capacity] = element; count += 1 }
        else { storage[start] = element; start = (start + 1) % capacity }
    }
    public subscript(index: Int) -> Element { precondition(index >= 0 && index < count); return storage[(start + index) % capacity]! }
    public var latest: Element? { isEmpty ? nil : self[count - 1] }
    public func orderedElements() -> [Element] { (0..<count).map { self[$0] } }
}
