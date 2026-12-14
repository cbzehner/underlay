import Foundation

public struct MetricGroup: OptionSet, Sendable, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let coreFast = Self(rawValue: 1 << 0)
    public static let perCore = Self(rawValue: 1 << 1)
    public static let network = Self(rawValue: 1 << 2)
    public static let processes = Self(rawValue: 1 << 3)
    public static let power = Self(rawValue: 1 << 4)
    public static let storage = Self(rawValue: 1 << 5)
    public static let storagePurgeable = Self(rawValue: 1 << 6)
    public static let aiQuotas = Self(rawValue: 1 << 7)
    public static let networkRoute = Self(rawValue: 1 << 8)
    public static let codingAgents = Self(rawValue: 1 << 9)
    public static let devPulse = Self(rawValue: 1 << 10)
    public static let devPorts = Self(rawValue: 1 << 11)
    public static let egressAtlas = Self(rawValue: 1 << 12)
}

public enum MetricKind: String, Codable, Sendable { case scalar, string, series, vector, state, table }

public enum MetricID: String, CaseIterable, Codable, Sendable {
    case cpuTotal = "cpu.total", cpuUser = "cpu.user", cpuSystem = "cpu.system", cpuCoreCount = "cpu.coreCount", cpuBusyCores = "cpu.busyCores"
    case memoryUsedFraction = "memory.usedFraction", memoryUsedBytes = "memory.usedBytes", memoryTotalBytes = "memory.totalBytes"
    case memoryAppBytes = "memory.appBytes", memoryWiredBytes = "memory.wiredBytes", memoryCompressedBytes = "memory.compressedBytes", memorySwapUsedBytes = "memory.swapUsedBytes"
    case networkRxRate = "network.rxRate", networkTxRate = "network.txRate", networkInterface = "network.interface"
    case hostLoad1m = "host.load1m", hostUptimeSec = "host.uptimeSec"
    case cpuHistory = "cpu.history", memoryHistory = "memory.history", networkRxHistory = "network.rxHistory", networkTxHistory = "network.txHistory"
    case cpuCores = "cpu.cores", memorySegments = "memory.segments"
    case memoryPressure = "memory.pressure"
    case procTopCpu = "proc.topCpu", procTopMem = "proc.topMem", procTopWakeups = "proc.topWakeups", procTopDisk = "proc.topDisk"
    case procRunaways = "proc.runaways", procSentinel = "proc.sentinel"
    case procRunawayCount = "proc.runawayCount", procWakeupsTotal = "proc.wakeupsTotal"
    case procSentinelState = "proc.sentinelState", procDeniedCount = "proc.deniedCount"
    case powerBatteryFraction = "power.batteryFraction", powerBatteryHealth = "power.batteryHealth"
    case powerCycleCount = "power.cycleCount", powerTimeRemainingSec = "power.timeRemainingSec"
    case powerWatts = "power.watts", powerSystemWatts = "power.systemWatts", powerAdapterWatts = "power.adapterWatts"
    case powerSleepLockCount = "power.sleepLockCount"
    case powerSource = "power.source", powerChargeState = "power.chargeState"
    case powerThermalState = "power.thermalState", powerLowPowerMode = "power.lowPowerMode"
    case powerWattsHistory = "power.wattsHistory", powerSystemWattsHistory = "power.systemWattsHistory"
    case powerSleepAssertions = "power.sleepAssertions"
    case diskReadRate = "disk.readRate", diskWriteRate = "disk.writeRate"
    case diskReadIops = "disk.readIops", diskWriteIops = "disk.writeIops", diskIops = "disk.iops"
    case diskTotalBytes = "disk.totalBytes", diskUsedBytes = "disk.usedBytes", diskNonPurgeableUsedBytes = "disk.nonPurgeableUsedBytes"
    case diskFreeBytes = "disk.freeBytes", diskPurgeableBytes = "disk.purgeableBytes", diskAvailableBytes = "disk.availableBytes"
    case diskUsedFraction = "disk.usedFraction", diskFreeFraction = "disk.freeFraction", diskAvailableFraction = "disk.availableFraction"
    case diskVolumeName = "disk.volumeName", diskHeadroomState = "disk.headroomState"
    case diskSegments = "disk.segments"
    case diskReadHistory = "disk.readHistory", diskWriteHistory = "disk.writeHistory"
    case aiQuotas = "ai.quotas", aiQuotaState = "ai.quotaState"
    case aiMaxUsedFraction = "ai.maxUsedFraction", aiMaxPaceDelta = "ai.maxPaceDelta"
    case aiHotCount = "ai.hotCount", aiProviderCount = "ai.providerCount"
    case aiTopProvider = "ai.topProvider"
    case aiTodayCostUsd = "ai.todayCostUsd", aiTodayTokens = "ai.todayTokens", aiCacheHitFraction = "ai.cacheHitFraction"
    case aiFeedAgeSec = "ai.feedAgeSec"
    case netLinkState = "net.linkState", netTunnelMode = "net.tunnelMode"
    case netHardwareKind = "net.hardwareKind", netVpnInterface = "net.vpnInterface", netVpnCount = "net.vpnCount"
    case netDnsPrimary = "net.dnsPrimary", netDnsCount = "net.dnsCount", netGateway = "net.gateway"
    case netMtu = "net.mtu", netLinkSpeedMbps = "net.linkSpeedMbps", netErrorsPerSec = "net.errorsPerSec"
    case netSessionRxBytes = "net.sessionRxBytes", netSessionTxBytes = "net.sessionTxBytes"
    case netRttMs = "net.rttMs", netJitterMs = "net.jitterMs", netLossFraction = "net.lossFraction", netRttTarget = "net.rttTarget"
    case netRttHistory = "net.rttHistory"
    case procAgents = "proc.agents", procAgentState = "proc.agentState"
    case procAgentCount = "proc.agentCount", procAgentActiveCount = "proc.agentActiveCount"
    case procAgentWaitingCount = "proc.agentWaitingCount", procAgentStalledCount = "proc.agentStalledCount"
    case procAgentBusyCores = "proc.agentBusyCores", procAgentMemBytes = "proc.agentMemBytes"
    case devBuilds = "dev.builds", devBuildState = "dev.buildState"
    case devBuildCount = "dev.buildCount", devBuildBusyCores = "dev.buildBusyCores"
    case devContainerRuntime = "dev.containerRuntime", devContainerCount = "dev.containerCount", devContainerMemBytes = "dev.containerMemBytes"
    case devWorktreeCount = "dev.worktreeCount", devDirtyWorktreeCount = "dev.dirtyWorktreeCount"
    case netListeners = "net.listeners", netListenerState = "net.listenerState"
    case netListenerCount = "net.listenerCount", netLanExposedCount = "net.lanExposedCount", netListenerClients = "net.listenerClients"
    case netEgressFlows = "net.egressFlows", netEgressState = "net.egressState"
    case netEgressFlowCount = "net.egressFlowCount", netEgressEndpointCount = "net.egressEndpointCount"
    case netEgressRegionCount = "net.egressRegionCount", netEgressAnomalyCount = "net.egressAnomalyCount"

    public var kind: MetricKind {
        switch self {
        case .networkInterface, .diskVolumeName, .aiTopProvider, .netHardwareKind, .netVpnInterface, .netDnsPrimary, .netGateway, .netRttTarget, .devContainerRuntime: return .string
        case .cpuHistory, .memoryHistory, .networkRxHistory, .networkTxHistory, .powerWattsHistory, .powerSystemWattsHistory, .diskReadHistory, .diskWriteHistory, .netRttHistory: return .series
        case .cpuCores, .memorySegments, .diskSegments: return .vector
        case .memoryPressure, .procSentinelState, .powerSource, .powerChargeState, .powerThermalState, .powerLowPowerMode, .diskHeadroomState, .aiQuotaState, .netLinkState, .netTunnelMode, .procAgentState, .devBuildState, .netListenerState, .netEgressState: return .state
        case .procTopCpu, .procTopMem, .procTopWakeups, .procTopDisk, .procRunaways, .procSentinel, .powerSleepAssertions, .aiQuotas, .procAgents, .devBuilds, .netListeners, .netEgressFlows: return .table
        default: return .scalar
        }
    }

    public var group: MetricGroup {
        switch self {
        case .cpuCores: return .perCore
        case .networkRxRate, .networkTxRate, .networkInterface, .networkRxHistory, .networkTxHistory: return .network
        case .procTopCpu, .procTopMem, .procTopWakeups, .procTopDisk, .procRunaways, .procSentinel,
             .procRunawayCount, .procWakeupsTotal, .procSentinelState, .procDeniedCount:
            return .processes
        case .powerBatteryFraction, .powerBatteryHealth, .powerCycleCount, .powerTimeRemainingSec,
             .powerWatts, .powerSystemWatts, .powerAdapterWatts, .powerSleepLockCount,
             .powerSource, .powerChargeState, .powerThermalState, .powerLowPowerMode,
             .powerWattsHistory, .powerSystemWattsHistory, .powerSleepAssertions:
            return .power
        case .diskPurgeableBytes, .diskAvailableBytes, .diskAvailableFraction, .diskNonPurgeableUsedBytes, .diskSegments:
            return [.storage, .storagePurgeable]
        case .diskReadRate, .diskWriteRate, .diskReadIops, .diskWriteIops, .diskIops,
             .diskTotalBytes, .diskUsedBytes, .diskFreeBytes, .diskUsedFraction, .diskFreeFraction,
             .diskVolumeName, .diskHeadroomState, .diskReadHistory, .diskWriteHistory:
            return .storage
        case .aiQuotas, .aiQuotaState, .aiMaxUsedFraction, .aiMaxPaceDelta,
             .aiHotCount, .aiProviderCount, .aiTopProvider,
             .aiTodayCostUsd, .aiTodayTokens, .aiCacheHitFraction, .aiFeedAgeSec:
            return .aiQuotas
        case .netLinkState, .netTunnelMode, .netHardwareKind, .netVpnInterface, .netVpnCount,
             .netDnsPrimary, .netDnsCount, .netGateway, .netMtu, .netLinkSpeedMbps, .netErrorsPerSec,
             .netSessionRxBytes, .netSessionTxBytes, .netRttMs, .netJitterMs, .netLossFraction,
             .netRttTarget, .netRttHistory:
            return .networkRoute
        case .procAgents, .procAgentState, .procAgentCount, .procAgentActiveCount,
             .procAgentWaitingCount, .procAgentStalledCount, .procAgentBusyCores, .procAgentMemBytes:
            return .codingAgents
        case .devBuilds, .devBuildState, .devBuildCount, .devBuildBusyCores,
             .devContainerRuntime, .devContainerCount, .devContainerMemBytes,
             .devWorktreeCount, .devDirtyWorktreeCount:
            return .devPulse
        case .netListeners, .netListenerState, .netListenerCount, .netLanExposedCount, .netListenerClients:
            return .devPorts
        case .netEgressFlows, .netEgressState, .netEgressFlowCount, .netEgressEndpointCount, .netEgressRegionCount, .netEgressAnomalyCount:
            return .egressAtlas
        default: return .coreFast
        }
    }

    public var validStates: [String]? {
        switch self {
        case .memoryPressure: return ["unknown", "normal", "warning", "critical"]
        case .procSentinelState: return ["nominal", "wakeups", "runaway", "sampling", "unavailable"]
        case .powerSource: return ["ac", "battery", "ups", "unknown", "unavailable"]
        case .powerChargeState: return ["charging", "discharging", "charged", "ac", "unavailable"]
        case .powerThermalState: return ["nominal", "fair", "serious", "critical", "unavailable"]
        case .powerLowPowerMode: return ["on", "off", "unavailable"]
        case .diskHeadroomState: return ["nominal", "tight", "low", "critical", "unavailable"]
        case .aiQuotaState: return ["nominal", "hot", "critical", "stale", "unavailable"]
        case .netLinkState: return ["online", "degraded", "offline", "unavailable"]
        case .netTunnelMode: return ["direct", "tunnel", "full", "offline", "unavailable"]
        case .procAgentState: return ["clear", "idle", "waiting", "active", "stalled", "approval", "error", "sampling", "unavailable"]
        case .devBuildState: return ["idle", "building", "hot", "sampling", "unavailable"]
        case .netListenerState: return ["clear", "local", "exposed", "partial", "unavailable"]
        case .netEgressState: return ["clear", "nominal", "anomaly", "partial", "unavailable"]
        default: return nil
        }
    }

    public enum SeriesUnit: Equatable, Sendable {
        case fraction, bytesPerSec, watts, signedWatts, milliseconds
    }

    public var seriesUnit: SeriesUnit? {
        switch self {
        case .cpuHistory, .memoryHistory: return .fraction
        case .networkRxHistory, .networkTxHistory, .diskReadHistory, .diskWriteHistory: return .bytesPerSec
        case .powerSystemWattsHistory: return .watts
        case .powerWattsHistory: return .signedWatts
        case .netRttHistory: return .milliseconds
        default: return nil
        }
    }

    public var collectionID: CollectionID? {
        switch self {
        case .procTopCpu: return .procTopCpu
        case .procTopMem: return .procTopMem
        case .procTopWakeups: return .procTopWakeups
        case .procTopDisk: return .procTopDisk
        case .procRunaways: return .procRunaways
        case .procSentinel: return .procSentinel
        case .powerSleepAssertions: return .powerSleepAssertions
        case .aiQuotas: return .aiQuotas
        case .procAgents: return .procAgents
        case .devBuilds: return .devBuilds
        case .netListeners: return .netListeners
        case .netEgressFlows: return .netEgressFlows
        default: return nil
        }
    }

    public var summary: String {
        switch self {
        case .cpuTotal: return "Aggregate CPU busy fraction (0..1)"
        case .cpuUser: return "User-space CPU fraction (0..1)"
        case .cpuSystem: return "Kernel/system CPU fraction (0..1)"
        case .cpuCoreCount: return "Logical CPU core count"
        case .cpuBusyCores: return "Aggregate busy core-equivalents"
        case .memoryUsedFraction: return "Used memory fraction (0..1)"
        case .memoryUsedBytes: return "Used memory bytes"
        case .memoryTotalBytes: return "Total physical RAM bytes"
        case .memoryAppBytes: return "App memory bytes"
        case .memoryWiredBytes: return "Wired kernel memory bytes"
        case .memoryCompressedBytes: return "Compressed memory bytes"
        case .memorySwapUsedBytes: return "Swap used bytes"
        case .networkRxRate: return "Primary interface receive bytes/sec"
        case .networkTxRate: return "Primary interface transmit bytes/sec"
        case .networkInterface: return "Primary interface name (e.g. en0)"
        case .hostLoad1m: return "1-minute load average"
        case .hostUptimeSec: return "System uptime seconds"
        case .cpuHistory: return "Recent CPU busy fraction series"
        case .memoryHistory: return "Recent memory used fraction series"
        case .networkRxHistory: return "Recent network Rx rate series"
        case .networkTxHistory: return "Recent network Tx rate series"
        case .cpuCores: return "Per-core CPU busy fractions (0..1)"
        case .memorySegments: return "Memory breakdown fractions [app, wired, compressed, swap]"
        case .memoryPressure: return "macOS memory pressure state (normal|warning|critical|unknown)"
        case .procTopCpu: return "Top processes sorted by CPU%"
        case .procTopMem: return "Top processes sorted by physical footprint"
        case .procTopWakeups: return "Top processes sorted by package idle wakeups/sec"
        case .procTopDisk: return "Top observed processes sorted by process-attributed disk read+write bytes/sec"
        case .procRunaways: return "Active flagged runaway or wakeup-storm processes"
        case .procSentinel: return "Runaway sentinel ledger (active runaways pinned over top idle wakeups)"
        case .procRunawayCount: return "Count of active flagged runaway or battery-draining processes"
        case .procWakeupsTotal: return "Aggregate observed package idle wakeups/sec"
        case .procSentinelState: return "Runaway sentinel state (nominal|wakeups|runaway|sampling|unavailable)"
        case .procDeniedCount: return "Count of processes denied rusage inspection"
        case .powerBatteryFraction: return "Battery charge fraction (0..1)"
        case .powerBatteryHealth: return "Battery full-charge health fraction vs design capacity (0..1)"
        case .powerCycleCount: return "Battery charge cycle count"
        case .powerTimeRemainingSec: return "Estimated battery time to empty or full in seconds"
        case .powerWatts: return "Signed battery net power in Watts (negative discharging, positive charging)"
        case .powerSystemWatts: return "Total system power load in Watts"
        case .powerAdapterWatts: return "External AC/USB-C adapter input power in Watts"
        case .powerSleepLockCount: return "Count of active sleep-blocking power assertions"
        case .powerSource: return "Active power source (ac|battery|ups|unknown|unavailable)"
        case .powerChargeState: return "Battery charge state (charging|discharging|charged|ac|unavailable)"
        case .powerThermalState: return "macOS thermal pressure state (nominal|fair|serious|critical|unavailable)"
        case .powerLowPowerMode: return "Low Power Mode state (on|off|unavailable)"
        case .powerWattsHistory: return "Recent signed battery power series in Watts"
        case .powerSystemWattsHistory: return "Recent system power load series in Watts"
        case .powerSleepAssertions: return "Active sleep-blocking IOPM power assertions"
        case .diskReadRate: return "Aggregate physical block storage read bytes/sec"
        case .diskWriteRate: return "Aggregate physical block storage write bytes/sec"
        case .diskReadIops: return "Aggregate physical block storage read operations/sec"
        case .diskWriteIops: return "Aggregate physical block storage write operations/sec"
        case .diskIops: return "Aggregate physical block storage read+write operations/sec"
        case .diskTotalBytes: return "Startup APFS container total capacity bytes"
        case .diskUsedBytes: return "Startup APFS container allocated bytes (total minus caller-free)"
        case .diskNonPurgeableUsedBytes: return "Allocated bytes excluding estimated purgeable caches (equals usedBytes when purgeable is unavailable)"
        case .diskFreeBytes: return "Startup Data volume strictly free bytes available to unprivileged writers"
        case .diskPurgeableBytes: return "Estimated macOS purgeable space bytes (unavailable until queried)"
        case .diskAvailableBytes: return "Estimated Finder-style available bytes (free plus purgeable; falls back to freeBytes when purgeable is unavailable)"
        case .diskUsedFraction: return "Startup APFS container allocated fraction (0..1)"
        case .diskFreeFraction: return "Startup Data volume strictly free fraction (0..1)"
        case .diskAvailableFraction: return "Estimated available fraction including purgeable space (0..1; falls back to freeFraction when purgeable is unavailable)"
        case .diskVolumeName: return "Startup Data volume display name"
        case .diskHeadroomState: return "Disk free-space headroom state (nominal|tight|low|critical|unavailable)"
        case .diskSegments: return "APFS space breakdown [non-purgeable used, purgeable] over container capacity"
        case .diskReadHistory: return "Recent physical disk read bytes/sec series"
        case .diskWriteHistory: return "Recent physical disk write bytes/sec series"
        case .aiQuotas: return "AI quota provider usage, pace-tick bars, and reset windows from local feed"
        case .aiQuotaState: return "Aggregate AI quota burn state (nominal|hot|critical|stale|unavailable)"
        case .aiMaxUsedFraction: return "Highest active provider window usage fraction (0..1)"
        case .aiMaxPaceDelta: return "Highest provider burn pace delta vs elapsed window (-1..1)"
        case .aiHotCount: return "Count of AI quota providers in hot or critical state (>=82% used, >22% ahead of pace, degraded, relogin, exhausted, or error)"
        case .aiProviderCount: return "Count of providers in local AI quota feed"
        case .aiTopProvider: return "Highest-pressure AI quota provider display name"
        case .aiTodayCostUsd: return "Today's reported AI spend in USD from local feed"
        case .aiTodayTokens: return "Today's reported AI token count from local feed"
        case .aiCacheHitFraction: return "Reported prompt cache hit fraction (0..1) from local feed"
        case .aiFeedAgeSec: return "Age of local AI quota feed in seconds"
        case .netLinkState: return "Primary network link state (online|degraded|offline|unavailable)"
        case .netTunnelMode: return "Active VPN/tunnel routing mode (direct|tunnel|full|offline|unavailable)"
        case .netHardwareKind: return "Primary interface hardware type (Wi-Fi, Ethernet, Thunderbolt, Tunnel)"
        case .netVpnInterface: return "Active VPN/tunnel interface name (e.g. utun4)"
        case .netVpnCount: return "Count of active routed VPN/tunnel interfaces"
        case .netDnsPrimary: return "Primary configured DNS resolver address"
        case .netDnsCount: return "Count of configured DNS resolvers"
        case .netGateway: return "Default router IP address"
        case .netMtu: return "Primary interface MTU in bytes"
        case .netLinkSpeedMbps: return "Reported primary interface link speed in Mbps"
        case .netErrorsPerSec: return "Primary interface packet errors and drops per second"
        case .netSessionRxBytes: return "Cumulative primary interface received bytes observed while route sampling is active"
        case .netSessionTxBytes: return "Cumulative primary interface transmitted bytes observed while route sampling is active"
        case .netRttMs: return "Optional round-trip latency in milliseconds from local net-rtt.json feed"
        case .netJitterMs: return "Optional latency jitter in milliseconds from local net-rtt.json feed"
        case .netLossFraction: return "Optional packet loss fraction (0..1) from local net-rtt.json feed"
        case .netRttTarget: return "Optional RTT probe target label from local net-rtt.json feed"
        case .netRttHistory: return "Recent optional RTT latency series in milliseconds"
        case .procAgents: return "Active user-owned coding agent processes (agy, claude, codex, pi, opencode, aider, cursor-agent) and worktrees"
        case .procAgentState: return "Coding agent fleet state (clear|idle|waiting|active|stalled|approval|error|sampling|unavailable)"
        case .procAgentCount: return "Total detected active coding agent processes"
        case .procAgentActiveCount: return "Count of coding agents currently thinking or running tools"
        case .procAgentWaitingCount: return "Count of coding agents recently active and waiting for input"
        case .procAgentStalledCount: return "Count of coding agents flagged as stalled/runaway"
        case .procAgentBusyCores: return "Aggregate core-equivalents consumed by detected coding agents"
        case .procAgentMemBytes: return "Aggregate physical memory footprint of detected coding agents"
        case .devBuilds: return "Active user-owned build/compiler/test toolchains grouped by toolchain and repo"
        case .devBuildState: return "Active local build toolchain state (idle|building|hot|sampling|unavailable)"
        case .devBuildCount: return "Count of detected local build/compiler/watcher worker processes"
        case .devBuildBusyCores: return "Aggregate core-equivalents consumed by active build toolchains"
        case .devContainerRuntime: return "Optional container runtime name from local dev-pulse.json feed"
        case .devContainerCount: return "Optional running container count from local dev-pulse.json feed"
        case .devContainerMemBytes: return "Optional container memory bytes from local dev-pulse.json feed"
        case .devWorktreeCount: return "Optional total git worktree count from local dev-pulse.json feed"
        case .devDirtyWorktreeCount: return "Optional dirty git worktree count from local dev-pulse.json feed"
        case .netListeners: return "User-owned local TCP listening ports, bind scopes, client counts, and memory"
        case .netListenerState: return "Local dev port exposure state (clear|local|exposed|partial|unavailable)"
        case .netListenerCount: return "Count of deduplicated user-owned per-process TCP listening ports"
        case .netLanExposedCount: return "Count of user-owned TCP listeners bound to wildcard or LAN addresses"
        case .netListenerClients: return "Total established TCP client connections held by listening processes"
        case .netEgressFlows: return "Active user-owned public IPv4/IPv6 egress flows with offline coarse GeoIP region (zero reverse DNS)"
        case .netEgressState: return "Public egress atlas state (clear|nominal|anomaly|partial|unavailable)"
        case .netEgressFlowCount: return "Total active user-owned public egress sockets (established TCP and connected UDP)"
        case .netEgressEndpointCount: return "Count of unique public remote IP addresses across active user egress flows"
        case .netEgressRegionCount: return "Count of unique coarse geographic regions across active user egress flows"
        case .netEgressAnomalyCount: return "Count of deduplicated public egress flows using non-standard outbound TCP or low UDP ports"
        }
    }
}

public enum ValueFormat: String, CaseIterable, Codable, Sendable {
    case pct0, pct1, signedPct0, gib1, bytes, rate, perSec, watts, signedWatts, duration, usd, count, ms, mbps, int, float1, float2, str, state, uptime
}

public enum MetricValue: Equatable, Sendable {
    case number(Double), string(String), state(String), unavailable
}

public enum TemplateSegment: Equatable, Sendable {
    case literal(String), value(MetricID, ValueFormat)
}

public struct PackValidationError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

func suggestion(_ input: String, _ candidates: [String]) -> String {
    guard input.count <= 64 else { return "" }
    let shortCandidates = candidates.filter { $0.count <= 64 }
    func distance(_ a: String, _ b: String) -> Int {
        let aa = Array(a), bb = Array(b)
        var row = Array(0...bb.count)
        for (i, x) in aa.enumerated() {
            var next = [i + 1]
            for (j, y) in bb.enumerated() {
                next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (x == y ? 0 : 1)))
            }
            row = next
        }
        return row[bb.count]
    }
    guard let best = shortCandidates.min(by: { distance(input, $0) < distance(input, $1) }),
          distance(input, best) <= max(2, input.count / 3) else { return "" }
    return "; did you mean '\(best)'?"
}

public struct TextTemplate: Equatable, Sendable {
    public let segments: [TemplateSegment]

    public init(_ text: String) throws {
        var parts: [TemplateSegment] = []
        var rest = text[...]
        while let start = rest.firstIndex(of: "{") {
            if start > rest.startIndex { parts.append(.literal(String(rest[..<start]))) }
            guard let end = rest[start...].firstIndex(of: "}") else {
                throw PackValidationError("Unclosed template placeholder")
            }
            let inner = rest[rest.index(after: start)..<end]
            let fields = inner.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count <= 2, let name = fields.first, !name.isEmpty else {
                throw PackValidationError("Invalid template placeholder")
            }
            let metricName = String(name)
            guard let metric = MetricID(rawValue: metricName) else {
                throw PackValidationError("Unknown metric '\(metricName)'" + suggestion(metricName, MetricID.allCases.map(\.rawValue)))
            }
            guard metric.kind == .scalar || metric.kind == .state || metric.kind == .string else {
                throw PackValidationError("Metric '\(metricName)' cannot be used in text template")
            }
            let format: ValueFormat
            if fields.count == 2 {
                let fmtStr = String(fields[1])
                guard let parsed = ValueFormat(rawValue: fmtStr) else {
                    throw PackValidationError("Unknown format '\(fmtStr)'" + suggestion(fmtStr, ValueFormat.allCases.map(\.rawValue)))
                }
                if metric.kind == .string && parsed != .str {
                    throw PackValidationError("String metric '\(metricName)' requires format 'str'")
                }
                format = parsed
            } else {
                format = metric.kind == .state ? .state : (metric.kind == .string ? .str : .float1)
            }
            parts.append(.value(metric, format))
            rest = rest[rest.index(after: end)...]
        }
        if !rest.isEmpty { parts.append(.literal(String(rest))) }
        self.segments = parts
    }

    public func render(resolve: (MetricID) -> MetricValue) -> String {
        segments.map { segment in
            switch segment {
            case .literal(let text): return text
            case .value(let id, let format):
                switch resolve(id) {
                case .string(let value), .state(let value): return value
                case .unavailable: return "--"
                case .number(let value):
                    switch format {
                    case .pct0: return formatFixed(value * 100, digits: 0) + "%"
                    case .pct1: return formatFixed(value * 100, digits: 1) + "%"
                    case .signedPct0: return formatSignedPct0(value)
                    case .gib1: return formatFixed(value / 1_073_741_824, digits: 1) + "G"
                    case .bytes: return formatBytes(value)
                    case .rate: return formatRate(value)
                    case .perSec: return formatPerSec(value)
                    case .watts: return formatWatts(value)
                    case .signedWatts: return formatSignedWatts(value)
                    case .duration: return formatDuration(value)
                    case .usd: return formatUSD(value)
                    case .count: return formatCompactCount(value)
                    case .ms: return formatMilliseconds(value)
                    case .mbps: return formatMbps(value)
                    case .int: return formatFixed(value, digits: 0)
                    case .float2: return formatFixed(value, digits: 2)
                    case .uptime: return formatUptime(value)
                    default: return formatFixed(value, digits: 1)
                    }
                }
            }
        }.joined()
    }
}

public func formatFixed(_ value: Double, digits: Int) -> String {
    guard value.isFinite, (0...6).contains(digits), abs(value) < 1e12 else { return "--" }
    let factor = pow(10.0, Double(digits))
    let rounded = (abs(value) * factor).rounded()
    let whole = UInt64(rounded / factor)
    let fraction = UInt64(rounded.truncatingRemainder(dividingBy: factor))
    let sign = value < 0 && rounded != 0 ? "-" : ""
    guard digits > 0 else { return sign + String(whole) }
    let tail = String(fraction)
    return sign + String(whole) + "." + String(repeating: "0", count: max(0, digits - tail.count)) + tail
}

public func formatBytes(_ value: Double) -> String {
    guard value.isFinite, value >= 0 else { return "--" }
    var n = value
    let units = ["B", "K", "M", "G", "T"]
    var i = 0
    while n >= 1024 && i < units.count - 1 { n /= 1024; i += 1 }
    return formatFixed(n, digits: i <= 1 ? 0 : 1) + units[i]
}

public func formatRate(_ value: Double) -> String {
    guard value.isFinite, value >= 0 else { return "--" }
    if value < 1024 { return formatFixed(value, digits: 0) + " B/s" }
    if value < 1_048_576 { return formatFixed(value / 1024, digits: 0) + " K/s" }
    if value < 1_073_741_824 { return formatFixed(value / 1_048_576, digits: 1) + " M/s" }
    return formatFixed(value / 1_073_741_824, digits: 1) + " G/s"
}

public func formatPerSec(_ value: Double) -> String {
    guard value.isFinite, value >= 0 else { return "--" }
    if value >= 10_000 { return formatFixed(value / 1_000, digits: 0) + "k/s" }
    if value >= 1_000 { return formatFixed(value / 1_000, digits: 1) + "k/s" }
    return formatFixed(value, digits: 0) + "/s"
}

public func formatWatts(_ value: Double) -> String {
    guard value.isFinite, abs(value) < 1e6 else { return "--" }
    return formatFixed(value, digits: 1) + "W"
}

public func formatSignedWatts(_ value: Double) -> String {
    guard value.isFinite, abs(value) < 1e6 else { return "--" }
    let rounded = (value * 10).rounded() / 10
    let normalized = rounded == 0 ? 0.0 : rounded
    if normalized > 0 { return "+" + formatFixed(normalized, digits: 1) + "W" }
    return formatFixed(normalized, digits: 1) + "W"
}

public func formatDuration(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < 1e12 else { return "--" }
    let totalMin = Int((value / 60.0).rounded())
    if totalMin >= 60 { return "\(totalMin / 60)h \(totalMin % 60)m" }
    if totalMin >= 1 { return "\(totalMin)m" }
    return value > 0 ? "<1m" : "0m"
}

/// Compact countdown for multi-day resets: switches to `Xd Yh` when `> 24h` so
/// narrow table columns never clip `152h 23m`, while keeping minute precision up to 24h.
public func formatResetDuration(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < 1e12 else { return "--" }
    let totalMin = Int((value / 60.0).rounded())
    if totalMin > 24 * 60 {
        let totalHours = Int((value / 3_600.0).rounded())
        return "\(totalHours / 24)d \(totalHours % 24)h"
    }
    return formatDuration(value)
}

public func formatUptime(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < 1e12 else { return "--" }
    let s = Int(value)
    return "\(s / 86400)d \((s % 86400) / 3600)h \((s % 3600) / 60)m"
}

public func formatUSD(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < 1e9 else { return "--" }
    return "$" + formatFixed(value, digits: 2)
}

public func formatCompactCount(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < 1e15 else { return "--" }
    if value >= 1_000_000_000 { return formatFixed(value / 1_000_000_000, digits: 1) + "B" }
    if value >= 1_000_000 { return formatFixed(value / 1_000_000, digits: 1) + "M" }
    if value >= 1_000 { return formatFixed(value / 1_000, digits: value >= 10_000 ? 0 : 1) + "K" }
    return formatFixed(value, digits: 0)
}

public func formatSignedPct0(_ value: Double) -> String {
    guard value.isFinite, abs(value) < 1e6 else { return "--" }
    let pct = Int((value * 100).rounded())
    if pct > 0 { return "+\(pct)%" }
    return "\(pct)%"
}

public func formatMilliseconds(_ value: Double) -> String {
    guard value.isFinite, value >= 0, value < 1e9 else { return "--" }
    if value > 0 && value < 0.5 { return "<1ms" }
    if value < 100 { return formatFixed(value, digits: 1) + "ms" }
    return formatFixed(value, digits: 0) + "ms"
}

public func formatMbps(_ value: Double) -> String {
    guard value.isFinite, value > 0, value < 1e9 else { return "--" }
    if value >= 1_000 { return formatFixed(value / 1_000, digits: value >= 10_000 ? 0 : 1) + "G" }
    return formatFixed(value, digits: 0) + "M"
}

public struct RGBA8: Equatable, Hashable, Codable, Sendable {
    public var r, g, b, a: UInt8
    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) { self.r = r; self.g = g; self.b = b; self.a = a }
    public init?(hex: String) {
        guard hex.first == "#" else { return nil }
        var s = String(hex.dropFirst())
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard (s.count == 6 || s.count == 8), let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(r: UInt8((v >> 16) & 255), g: UInt8((v >> 8) & 255), b: UInt8(v & 255))
        } else {
            self.init(r: UInt8((v >> 24) & 255), g: UInt8((v >> 16) & 255), b: UInt8((v >> 8) & 255), a: UInt8(v & 255))
        }
    }
    public func relativeLuminance() -> Double {
        func ch(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)
    }
    public func composited(over bg: RGBA8) -> RGBA8 {
        let f = Double(a) / 255, ba = Double(bg.a) / 255, out = f + ba * (1 - f)
        func mix(_ x: UInt8, _ y: UInt8) -> UInt8 { out == 0 ? 0 : UInt8((Double(x) * f / out + Double(y) * ba * (1 - f) / out).rounded()) }
        return RGBA8(r: mix(r, bg.r), g: mix(g, bg.g), b: mix(b, bg.b), a: UInt8((out * 255).rounded()))
    }
    public func contrastRatio(against other: RGBA8) -> Double {
        let x = relativeLuminance(), y = other.relativeLuminance()
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

public enum PackMode: String, CaseIterable, Equatable, Codable, Sendable {
    case full, compact
    public var label: String { self == .full ? "Full Desktop" : "Compact" }
}
public enum ChromeStyle: String, CaseIterable, Equatable, Codable, Sendable { case box, chamfer, brackets, elbow, block, hazard, none }
public enum PanelModule: String, CaseIterable, Equatable, Codable, Sendable {
    case agents, aiQuotas, devPorts, devPulse, egressAtlas, route, cpu, memoryDisk, power, storageIo, sentinel, sleepLocks
}
public enum WidgetKind: String, CaseIterable, Equatable, Codable, Sendable { case dotPlot, trace, arc, segments, matrix, text, table, hazard, atlas }
public enum WidgetRole: String, CaseIterable, Equatable, Codable, Sendable { case standard, header }
public enum PlotStyle: String, CaseIterable, Equatable, Codable, Sendable { case braille, lagometer, mirror, line, area }
public enum AnchorKind: String, CaseIterable, Equatable, Codable, Sendable { case fill, topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight }
public enum StackAxis: String, CaseIterable, Equatable, Codable, Sendable { case v, h, z }
public enum TextAlign: String, CaseIterable, Equatable, Codable, Sendable { case leading, center, trailing }
public enum RuleOp: String, CaseIterable, Equatable, Codable, Sendable { case gt, gte, lt, lte, eq }
public enum LengthSpec: Equatable, Sendable { case pt(Double), percent(Double), vmin(Double) }
public enum TrackSpec: Equatable, Sendable { case fr(Double), pt(Double) }

public enum CollectionID: String, CaseIterable, Equatable, Codable, Sendable {
    case procTopCpu = "proc.topCpu"
    case procTopMem = "proc.topMem"
    case procTopWakeups = "proc.topWakeups"
    case procTopDisk = "proc.topDisk"
    case procRunaways = "proc.runaways"
    case procSentinel = "proc.sentinel"
    case powerSleepAssertions = "power.sleepAssertions"
    case aiQuotas = "ai.quotas"
    case procAgents = "proc.agents"
    case devBuilds = "dev.builds"
    case netListeners = "net.listeners"
    case netEgressFlows = "net.egressFlows"

    public var supportedFields: [TableField] {
        switch self {
        case .procTopCpu, .procTopMem, .procTopWakeups, .procTopDisk, .procRunaways, .procSentinel:
            return [.name, .pid, .cpuPct, .cores, .mem, .wakeups, .diskRead, .diskWrite, .flag, .hotFor]
        case .powerSleepAssertions:
            return [.name, .pid, .assertionType, .reason, .age]
        case .aiQuotas:
            return [.name, .window, .quotaBar, .usedPct, .pace, .reset]
        case .procAgents:
            return [.agent, .worktree, .agentState, .pid, .cpuPct, .cores, .mem]
        case .devBuilds:
            return [.toolchain, .repo, .buildState, .elapsed, .cpuPct, .mem]
        case .netListeners:
            return [.port, .name, .bindAddr, .clients, .mem, .pid]
        case .netEgressFlows:
            return [.name, .endpoint, .region, .remotePort, .proto, .flows, .pid]
        }
    }
}

public enum TableColumnKind: String, CaseIterable, Equatable, Codable, Sendable {
    case text, pill, meter
}

public enum TableTone: String, CaseIterable, Equatable, Codable, Sendable {
    case neutral, muted, accent, ok, warning, critical
}

public enum TableField: String, CaseIterable, Equatable, Codable, Sendable {
    case name, pid, cpuPct, cores, mem, wakeups, diskRead, diskWrite, flag, hotFor
    case assertionType, reason, age
    case window, quotaBar, usedPct, pace, reset
    case agent, worktree, agentState
    case toolchain, repo, buildState, elapsed
    case port, bindAddr, clients
    case endpoint, region, remotePort, proto, flows

    public var defaultLabel: String {
        switch self {
        case .name: return "PROCESS"
        case .pid: return "PID"
        case .cpuPct: return "CPU"
        case .cores: return "CORES"
        case .mem: return "MEM"
        case .wakeups: return "WKUP"
        case .diskRead: return "RD/s"
        case .diskWrite: return "WR/s"
        case .flag: return "STATE"
        case .hotFor: return "HOT"
        case .assertionType: return "LOCK"
        case .reason: return "REASON"
        case .age: return "HELD"
        case .window: return "WIN"
        case .quotaBar: return "USAGE"
        case .usedPct: return "USED"
        case .pace: return "PACE"
        case .reset: return "RESET"
        case .agent: return "AGENT"
        case .worktree: return "WORKTREE"
        case .agentState: return "STATE"
        case .toolchain: return "TOOLCHAIN"
        case .repo: return "REPO"
        case .buildState: return "STATE"
        case .elapsed: return "ELAPSED"
        case .port: return "PORT"
        case .bindAddr: return "BIND"
        case .clients: return "CLI"
        case .endpoint: return "ENDPOINT"
        case .region: return "REGION"
        case .remotePort: return "PORT"
        case .proto: return "PROTO"
        case .flows: return "CNT"
        }
    }

    public var defaultKind: TableColumnKind {
        if self == .quotaBar { return .meter }
        if self == .flag || self == .assertionType || self == .pace || self == .agentState || self == .buildState || self == .bindAddr || self == .region { return .pill }
        return .text
    }

    public var supportsMeter: Bool {
        self == .quotaBar
    }

    public var defaultAlign: TextAlign {
        switch self {
        case .name, .flag, .assertionType, .reason, .window, .quotaBar, .pace, .agent, .worktree, .agentState, .toolchain, .repo, .buildState, .port, .bindAddr, .endpoint, .region, .proto: return .leading
        case .pid, .cpuPct, .cores, .mem, .wakeups, .diskRead, .diskWrite, .hotFor, .age, .usedPct, .reset, .elapsed, .clients, .remotePort, .flows: return .trailing
        }
    }

    public var defaultWidth: TrackSpec {
        switch self {
        case .name: return .fr(1)
        case .pid: return .pt(48)
        case .cpuPct: return .pt(52)
        case .cores: return .pt(52)
        case .mem: return .pt(52)
        case .wakeups: return .pt(58)
        case .diskRead: return .pt(66)
        case .diskWrite: return .pt(66)
        case .flag: return .pt(100)
        case .hotFor: return .pt(46)
        case .assertionType: return .pt(80)
        case .reason: return .fr(1.2)
        case .age: return .pt(48)
        case .window: return .pt(38)
        case .quotaBar: return .fr(1.1)
        case .usedPct: return .pt(46)
        case .pace: return .pt(82)
        case .reset: return .pt(56)
        case .agent: return .pt(82)
        case .worktree: return .fr(1.1)
        case .agentState: return .pt(80)
        case .toolchain: return .fr(1)
        case .repo: return .fr(0.95)
        case .buildState: return .pt(56)
        case .elapsed: return .pt(56)
        case .port: return .pt(56)
        case .bindAddr: return .pt(96)
        case .clients: return .pt(40)
        case .endpoint: return .fr(1.15)
        case .region: return .pt(72)
        case .remotePort: return .pt(52)
        case .proto: return .pt(38)
        case .flows: return .pt(34)
        }
    }
}

public struct TableColumnSpec: Equatable, Sendable {
    public var field: TableField
    public var label: String
    public var kind: TableColumnKind
    public var align: TextAlign
    public var width: TrackSpec

    public init(
        field: TableField,
        label: String? = nil,
        kind: TableColumnKind? = nil,
        align: TextAlign? = nil,
        width: TrackSpec? = nil
    ) {
        self.field = field
        self.label = label ?? field.defaultLabel
        self.kind = kind ?? field.defaultKind
        self.align = align ?? field.defaultAlign
        self.width = width ?? field.defaultWidth
    }
}

public struct PackSize: Equatable, Sendable {
    public var width, height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

public struct PackRect: Equatable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public func union(_ b: Self) -> Self {
        let l = min(x, b.x), t = min(y, b.y)
        return Self(x: l, y: t, width: max(x + width, b.x + b.width) - l, height: max(y + height, b.y + b.height) - t)
    }
    public func clamped(to b: Self) -> Self {
        let l = max(x, b.x), t = max(y, b.y)
        let r = max(l, min(x + width, b.x + b.width)), d = max(t, min(y + height, b.y + b.height))
        return Self(x: min(l, b.x + b.width), y: min(t, b.y + b.height), width: r - l, height: d - t)
    }
    public func snapped(scale: Double) -> Self {
        guard scale.isFinite, scale > 0 else { return self }
        let l = (x * scale).rounded() / scale, t = (y * scale).rounded() / scale
        let r = ((x + width) * scale).rounded() / scale, b = ((y + height) * scale).rounded() / scale
        return Self(x: l, y: t, width: max(0, r - l), height: max(0, b - t))
    }
}

public struct ArcSweep: Equatable, Sendable {
    public var startDeg, endDeg: Double
    public init(startDeg: Double, endDeg: Double) { self.startDeg = startDeg; self.endDeg = endDeg }
}

public struct CompiledWidget: Equatable, Sendable {
    public var kind: WidgetKind
    public var role: WidgetRole = .standard
    public var bind: [MetricID]
    public var template: TextTemplate?
    public var color: RGBA8
    public var secondaryColor: RGBA8?
    public var fontSize: Double
    public var align: TextAlign
    public var style: PlotStyle?
    public var columns: Int
    public var tableColumns: [TableColumnSpec]?
    public var rows: Int
    public var size: TrackSpec
    public var aspect: Double?
    public var prefix: String?
    public var sweep: ArcSweep?
    public var lineWidth: Double
    public var dash: [Double]?
    public var radiusScale: Double
}

public struct CompiledPanel: Equatable, Sendable {
    public var id: String
    public var title: String?
    public var chrome: ChromeStyle
    public var hasExplicitChrome: Bool = false
    public var scrim: RGBA8
    public var border: RGBA8
    public var accent: RGBA8
    public var cornerRadius: Double
    public var inset: Double
    public var gap: Double
    public var stack: StackAxis
    public var widgets: [CompiledWidget]
    public var collapseWhenUnavailable: MetricID?
}

public struct CompiledCell: Equatable, Sendable {
    public var panel: String
    public var col, row, colSpan, rowSpan: Int
}

public struct CompiledRegion: Equatable, Sendable {
    public var anchor: AnchorKind
    public var inset: Double
    public var gap: Double
    public var width: LengthSpec
    public var height: LengthSpec
    public var cols: [TrackSpec]
    public var rows: [TrackSpec]
    public var cells: [CompiledCell]
}

public struct CompiledLayout: Equatable, Sendable {
    public var regions: [CompiledRegion]
    public var maxAspect: Double?
    public var portrait: String?
}

public struct RuleOverride: Equatable, Sendable {
    public var accent: RGBA8?
    public var border: RGBA8?
    public var scrim: RGBA8?
    public var chrome: ChromeStyle?
    public init(accent: RGBA8? = nil, border: RGBA8? = nil, scrim: RGBA8? = nil, chrome: ChromeStyle? = nil) {
        self.accent = accent; self.border = border; self.scrim = scrim; self.chrome = chrome
    }
}

public struct CompiledRule: Equatable, Sendable {
    public var scope: String?
    public var metric: MetricID
    public var op: RuleOp
    public var numericValue: Double?
    public var clearNumericValue: Double?
    public var stateValue: String?
    public var holdTicks: Int
    public var set: RuleOverride
}

public struct CompiledPack: Equatable, Sendable {
    public var id, name, description: String
    public var panels: [String: CompiledPanel]
    public var layouts: [String: CompiledLayout]
    public var rules: [CompiledRule]
    public var requiredGroups: MetricGroup
    public var themeStyle: ThemeStyle = .terminalDefault
}

public struct PackInsets: Equatable, Sendable {
    public var top, left, bottom, right: Double
    public init(top: Double, left: Double, bottom: Double, right: Double) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
    public init(uniform: Double) {
        self.top = uniform; self.left = uniform; self.bottom = uniform; self.right = uniform
    }
}

public struct ResolvedPanelChrome: Equatable, Sendable {
    public var isCompact: Bool
    public var hasHeaderWidget: Bool
    public var contentInsets: PackInsets
    public var lcarsRailWidth: Double
    public var lcarsHeaderHeight: Double
    public var serialCode: String
    public var panelIndex: Int

    public init(
        isCompact: Bool = false,
        hasHeaderWidget: Bool = false,
        contentInsets: PackInsets = PackInsets(uniform: 10),
        lcarsRailWidth: Double = 0,
        lcarsHeaderHeight: Double = 0,
        serialCode: String = "0001",
        panelIndex: Int = 1
    ) {
        self.isCompact = isCompact
        self.hasHeaderWidget = hasHeaderWidget
        self.contentInsets = contentInsets
        self.lcarsRailWidth = lcarsRailWidth
        self.lcarsHeaderHeight = lcarsHeaderHeight
        self.serialCode = serialCode
        self.panelIndex = panelIndex
    }
}

public struct PlacedWidget: Equatable, Sendable {
    public var widget: CompiledWidget
    public var rect: PackRect
}

public struct PlacedPanel: Equatable, Sendable {
    public var panel: CompiledPanel
    public var rect: PackRect
    public var widgets: [PlacedWidget]
    public var chromeLayout: ResolvedPanelChrome = ResolvedPanelChrome()
    public var rasterBytes: Int = 0
}

public struct ResourceEstimate: Equatable, Sendable {
    public var expandedLayers = 0
    public var plotTexels = 0
    public var shapeAreaPx = 0
    public var ownedRasterBytes = 0
    public init(expandedLayers: Int = 0, plotTexels: Int = 0, shapeAreaPx: Int = 0, ownedRasterBytes: Int = 0) {
        self.expandedLayers = expandedLayers
        self.plotTexels = plotTexels
        self.shapeAreaPx = shapeAreaPx
        self.ownedRasterBytes = ownedRasterBytes
    }
    public func adding(_ other: ResourceEstimate) -> ResourceEstimate {
        ResourceEstimate(
            expandedLayers: expandedLayers + other.expandedLayers,
            plotTexels: plotTexels + other.plotTexels,
            shapeAreaPx: shapeAreaPx + other.shapeAreaPx,
            ownedRasterBytes: ownedRasterBytes + other.ownedRasterBytes
        )
    }
}

public struct ResolvedDisplayPlan: Equatable, Sendable {
    public var panels: [PlacedPanel]
    public var windowBounds: PackRect
    public var resources: ResourceEstimate
    public var requiredGroups: MetricGroup
    public var warnings: [String]
    public var collapsiblePanelIDs: Set<String> = []
    public var hasCollapsedPanels: Bool = false
}

public struct DisplayFixture: Equatable, Sendable {
    public var name: String
    public var size: PackSize
    public var backingScale: Double
    public var visibleRect: PackRect { PackRect(x: 0, y: 0, width: size.width, height: size.height) }
}
