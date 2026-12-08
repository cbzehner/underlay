import Foundation

public struct SampleCapabilities: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let coreFast = Self(rawValue: 1 << 0)
    public static let perCore = Self(rawValue: 1 << 1)
    public static let network = Self(rawValue: 1 << 2)
    public static let processes = Self(rawValue: 1 << 3)
    public static let power = Self(rawValue: 1 << 4)
    public static let all: Self = [.coreFast, .perCore, .network, .processes, .power]
}
public struct HostSnapshot: Equatable, Codable, Sendable {
    public var load1m, uptimeSeconds: Double
    public init(load1m: Double, uptimeSeconds: Double) { self.load1m = load1m; self.uptimeSeconds = uptimeSeconds }
}
public struct ProcessKey: Hashable, Codable, Sendable {
    public var pid: Int32
    public var startAbstime: UInt64
    public init(pid: Int32, startAbstime: UInt64) { self.pid = pid; self.startAbstime = startAbstime }
}
public struct RawProcessUsage: Equatable, Sendable {
    public var startAbstime, userTime, systemTime, footprintBytes, pkgIdleWakeups: UInt64
    public init(startAbstime: UInt64, userTime: UInt64, systemTime: UInt64, footprintBytes: UInt64, pkgIdleWakeups: UInt64 = 0) {
        self.startAbstime = startAbstime; self.userTime = userTime; self.systemTime = systemTime; self.footprintBytes = footprintBytes; self.pkgIdleWakeups = pkgIdleWakeups
    }
}
public enum ProcessReadResult: Equatable, Sendable {
    case usage(RawProcessUsage), denied, exited, unavailable
}
public enum ProcessFlag: String, Equatable, Codable, Sendable {
    case none, highCpu, orphanCpu, wakeups
}
public protocol ProcessProbe {
    func listPIDs() -> [Int32]
    func readUsage(pid: Int32) -> ProcessReadResult
    func name(pid: Int32) -> String?
    func executablePath(pid: Int32) -> String?
    func parentPid(pid: Int32) -> Int32?
    func currentAbsoluteTime() -> UInt64
}
public extension ProcessProbe {
    func executablePath(pid: Int32) -> String? { nil }
    func parentPid(pid: Int32) -> Int32? { nil }
    func currentAbsoluteTime() -> UInt64 { 0 }
}
public struct ProcessRow: Equatable, Codable, Sendable {
    public var key: ProcessKey
    public var name: String
    // CPU percentage is expressed in percent of one core: 100 means one full core.
    public var cpuPercent: Double
    public var footprintBytes: UInt64
    public var flag: ProcessFlag
    public var awakeAgeSeconds: Double
    public var observedHotSeconds: Double
    public var pkgWakeupsPerSec: Double
    public var executablePath: String?
    public var parentPid: Int32?
    public init(
        key: ProcessKey, name: String, cpuPercent: Double, footprintBytes: UInt64,
        flag: ProcessFlag = .none, awakeAgeSeconds: Double = 0, observedHotSeconds: Double = 0,
        pkgWakeupsPerSec: Double = 0, executablePath: String? = nil, parentPid: Int32? = nil
    ) {
        self.key = key; self.name = name; self.cpuPercent = cpuPercent; self.footprintBytes = footprintBytes
        self.flag = flag; self.awakeAgeSeconds = awakeAgeSeconds; self.observedHotSeconds = observedHotSeconds
        self.pkgWakeupsPerSec = pkgWakeupsPerSec; self.executablePath = executablePath; self.parentPid = parentPid
    }
}
public enum SampleFreshness: String, Equatable, Codable, Sendable {
    case live, baseline, stale, unavailable, permissionDenied
}
public struct SampleCoverage: Equatable, Codable, Sendable {
    public var observedCount: Int
    public var deniedCount: Int
    public var isPartial: Bool { deniedCount > 0 }
    public init(observedCount: Int, deniedCount: Int) {
        self.observedCount = observedCount; self.deniedCount = deniedCount
    }
}
public struct DomainStatus: Equatable, Codable, Sendable {
    public var freshness: SampleFreshness
    public var updatedMonotonicNs: UInt64?
    public var coverage: SampleCoverage?
    public init(freshness: SampleFreshness, updatedMonotonicNs: UInt64? = nil, coverage: SampleCoverage? = nil) {
        self.freshness = freshness; self.updatedMonotonicNs = updatedMonotonicNs; self.coverage = coverage
    }
}
public struct ProcessSnapshot: Equatable, Codable, Sendable {
    public var topCpu, topMem, topWakeups, runaways: [ProcessRow]
    public var deniedCount: Int
    public var observedCount: Int
    public var totalPkgWakeupsPerSec: Double
    public var otherCpuPercent: Double?
    public var isBaseline: Bool
    public var status: DomainStatus
    public init(
        topCpu: [ProcessRow], topMem: [ProcessRow], deniedCount: Int, otherCpuPercent: Double?, isBaseline: Bool,
        runaways: [ProcessRow] = [], topWakeups: [ProcessRow] = [], totalPkgWakeupsPerSec: Double = 0,
        observedCount: Int? = nil, status: DomainStatus? = nil
    ) {
        self.topCpu = topCpu; self.topMem = topMem; self.topWakeups = topWakeups; self.runaways = runaways
        self.deniedCount = deniedCount; self.otherCpuPercent = otherCpuPercent; self.isBaseline = isBaseline
        let obs = observedCount ?? Set((topCpu + topMem + topWakeups + runaways).map(\.key)).count
        self.observedCount = obs
        self.totalPkgWakeupsPerSec = totalPkgWakeupsPerSec
        if let status {
            self.status = status
        } else {
            let freshness: SampleFreshness
            if obs == 0 && deniedCount > 0 {
                freshness = .permissionDenied
            } else if obs == 0 {
                freshness = .unavailable
            } else if isBaseline {
                freshness = .baseline
            } else {
                freshness = .live
            }
            self.status = DomainStatus(freshness: freshness, coverage: SampleCoverage(observedCount: obs, deniedCount: deniedCount))
        }
    }
}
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
public enum ThermalLevel: Int, Equatable, Codable, Sendable {
    case nominal = 0, fair = 1, serious = 2, critical = 3
    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }
}
public enum PowerSourceKind: String, Equatable, Codable, Sendable {
    case ac, battery, ups, unknown
    public var label: String {
        switch self {
        case .ac: return "AC"
        case .battery: return "Battery"
        case .ups: return "UPS"
        case .unknown: return "Unknown"
        }
    }
}
public enum SleepAssertionScope: String, Equatable, Codable, Sendable {
    case display, system, hardSystem, disk
    public var pillLabel: String {
        switch self {
        case .display: return "DISPLAY"
        case .system: return "SYS SLEEP"
        case .hardSystem: return "NO SLEEP"
        case .disk: return "DISK"
        }
    }
    public var severity: Int {
        switch self {
        case .hardSystem: return 3
        case .display: return 2
        case .system: return 1
        case .disk: return 0
        }
    }
}
public struct RawSleepAssertion: Equatable, Codable, Sendable {
    public var pid: Int32
    public var processName: String
    public var assertionType: String
    public var assertionName: String
    public var startUnixSeconds: Double?
    public init(pid: Int32, processName: String, assertionType: String, assertionName: String, startUnixSeconds: Double? = nil) {
        self.pid = pid; self.processName = processName; self.assertionType = assertionType
        self.assertionName = assertionName; self.startUnixSeconds = startUnixSeconds
    }
}
public struct SleepAssertionRow: Equatable, Codable, Sendable {
    public var pid: Int32
    public var processName: String
    public var assertionType: String
    public var assertionName: String
    public var scope: SleepAssertionScope
    public var ageSeconds: Double?
    public init(pid: Int32, processName: String, assertionType: String, assertionName: String, scope: SleepAssertionScope, ageSeconds: Double? = nil) {
        self.pid = pid; self.processName = processName; self.assertionType = assertionType
        self.assertionName = assertionName; self.scope = scope; self.ageSeconds = ageSeconds
    }
}
public struct RawPowerStats: Equatable, Codable, Sendable {
    public var source: PowerSourceKind
    public var hasBattery: Bool
    public var isCharging: Bool
    public var isCharged: Bool
    public var isLowPowerMode: Bool
    public var batteryFraction: Double?
    public var batteryHealthFraction: Double?
    public var cycleCount: Int?
    public var timeRemainingSeconds: Double?
    public var batteryWatts: Double?
    public var systemWatts: Double?
    public var adapterWatts: Double?
    public var thermalLevel: ThermalLevel
    public var assertions: [RawSleepAssertion]?
    public init(
        source: PowerSourceKind, hasBattery: Bool, isCharging: Bool, isCharged: Bool, isLowPowerMode: Bool,
        batteryFraction: Double? = nil, batteryHealthFraction: Double? = nil, cycleCount: Int? = nil,
        timeRemainingSeconds: Double? = nil, batteryWatts: Double? = nil, systemWatts: Double? = nil,
        adapterWatts: Double? = nil, thermalLevel: ThermalLevel = .nominal, assertions: [RawSleepAssertion]? = []
    ) {
        self.source = source; self.hasBattery = hasBattery; self.isCharging = isCharging; self.isCharged = isCharged
        self.isLowPowerMode = isLowPowerMode; self.batteryFraction = batteryFraction
        self.batteryHealthFraction = batteryHealthFraction; self.cycleCount = cycleCount
        self.timeRemainingSeconds = timeRemainingSeconds; self.batteryWatts = batteryWatts
        self.systemWatts = systemWatts; self.adapterWatts = adapterWatts
        self.thermalLevel = thermalLevel; self.assertions = assertions
    }
}
public struct PowerSnapshot: Equatable, Codable, Sendable {
    public var source: PowerSourceKind
    public var hasBattery: Bool
    public var isCharging: Bool
    public var isCharged: Bool
    public var isLowPowerMode: Bool
    public var batteryFraction: Double?
    public var batteryHealthFraction: Double?
    public var cycleCount: Int?
    public var timeRemainingSeconds: Double?
    public var batteryWatts: Double?
    public var systemWatts: Double?
    public var adapterWatts: Double?
    public var thermalLevel: ThermalLevel
    public var sleepAssertions: [SleepAssertionRow]
    public var totalSleepAssertionCount: Int
    public var assertionsAvailable: Bool
    public var status: DomainStatus
    public init(
        source: PowerSourceKind, hasBattery: Bool, isCharging: Bool, isCharged: Bool, isLowPowerMode: Bool,
        batteryFraction: Double? = nil, batteryHealthFraction: Double? = nil, cycleCount: Int? = nil,
        timeRemainingSeconds: Double? = nil, batteryWatts: Double? = nil, systemWatts: Double? = nil,
        adapterWatts: Double? = nil, thermalLevel: ThermalLevel = .nominal, sleepAssertions: [SleepAssertionRow] = [],
        totalSleepAssertionCount: Int? = nil, assertionsAvailable: Bool = true,
        status: DomainStatus = DomainStatus(freshness: .live)
    ) {
        self.source = source; self.hasBattery = hasBattery; self.isCharging = isCharging; self.isCharged = isCharged
        self.isLowPowerMode = isLowPowerMode; self.batteryFraction = batteryFraction
        self.batteryHealthFraction = batteryHealthFraction; self.cycleCount = cycleCount
        self.timeRemainingSeconds = timeRemainingSeconds; self.batteryWatts = batteryWatts
        self.systemWatts = systemWatts; self.adapterWatts = adapterWatts
        self.thermalLevel = thermalLevel; self.sleepAssertions = sleepAssertions
        self.totalSleepAssertionCount = totalSleepAssertionCount ?? sleepAssertions.count
        self.assertionsAvailable = assertionsAvailable
        self.status = status
    }
}
public struct RawSystemSample: Equatable, Codable, Sendable {
    public var cpuTicks: [CoreCPUTicks]
    public var perfLevels: [PerfLevelInfo]
    public var memory: RawMemoryStats
    public var network: RawNetworkStats?
    public var host: HostSnapshot
    public var power: RawPowerStats?
    public init(cpuTicks: [CoreCPUTicks], perfLevels: [PerfLevelInfo], memory: RawMemoryStats, network: RawNetworkStats?, host: HostSnapshot = HostSnapshot(load1m: 0, uptimeSeconds: 0), power: RawPowerStats? = nil) {
        self.cpuTicks = cpuTicks; self.perfLevels = perfLevels; self.memory = memory; self.network = network; self.host = host; self.power = power
    }
}
public protocol SystemProbe {
    func readSample() -> RawSystemSample
    func readSample(capabilities: SampleCapabilities) -> RawSystemSample
}
public extension SystemProbe {
    func readSample(capabilities: SampleCapabilities) -> RawSystemSample { readSample() }
}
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
    public var wallUnixSeconds: Double?
    public var cpu: CPUSnapshot
    public var memory: MemorySnapshot
    public var network: NetworkSnapshot
    public var quantized: QuantizedTelemetry
    public var host: HostSnapshot
    public var processes: ProcessSnapshot?
    public var power: PowerSnapshot?
    public init(
        monotonicNs: UInt64, wallUnixSeconds: Double? = nil,
        cpu: CPUSnapshot, memory: MemorySnapshot, network: NetworkSnapshot, quantized: QuantizedTelemetry,
        host: HostSnapshot = HostSnapshot(load1m: 0, uptimeSeconds: 0), processes: ProcessSnapshot? = nil,
        power: PowerSnapshot? = nil
    ) {
        self.monotonicNs = monotonicNs; self.wallUnixSeconds = wallUnixSeconds
        self.cpu = cpu; self.memory = memory; self.network = network; self.quantized = quantized
        self.host = host; self.processes = processes; self.power = power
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
