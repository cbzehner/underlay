import Foundation
import TelemetryCore

public func formatShortDuration(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    if total >= 86_400 { return "\(total / 86_400)d \((total % 86_400) / 3_600)h" }
    if total >= 3_600 { return "\(total / 3_600)h" }
    if total >= 60 { return "\(total / 60)m" }
    return "\(total)s"
}

public func formatRunawayTag(_ row: ProcessRow) -> String {
    switch row.flag {
    case .orphanCpu:
        return "ORPHAN \(formatShortDuration(max(row.observedHotSeconds, row.awakeAgeSeconds)))"
    case .highCpu:
        return "RUNAWAY \(formatShortDuration(row.observedHotSeconds))"
    case .wakeups:
        return "WAKE \(Int(row.pkgWakeupsPerSec.rounded()))/s"
    case .none:
        return ""
    }
}

public struct TelemetryFrame: Sendable {
    public let snapshot: TelemetrySnapshot
    public let cpuHistory, memoryHistory, netRxHistory, netTxHistory: [Double]
    public let powerWattsHistory, powerSystemWattsHistory: [Double]
    public let diskReadHistory, diskWriteHistory: [Double]
    public let netRttHistory: [Double]
    public let packError: String?
    public let ignoredProcessKeys: Set<ProcessKey>
    public let aiQuotasDisplay: AIQuotasDisplayMode

    public init(
        snapshot: TelemetrySnapshot,
        cpuHistory: [Double], memoryHistory: [Double], netRxHistory: [Double], netTxHistory: [Double],
        powerWattsHistory: [Double] = [], powerSystemWattsHistory: [Double] = [],
        diskReadHistory: [Double] = [], diskWriteHistory: [Double] = [],
        netRttHistory: [Double] = [],
        packError: String?, ignoredProcessKeys: Set<ProcessKey> = [],
        aiQuotasDisplay: AIQuotasDisplayMode = .used
    ) {
        self.snapshot = snapshot
        self.cpuHistory = cpuHistory; self.memoryHistory = memoryHistory
        self.netRxHistory = netRxHistory; self.netTxHistory = netTxHistory
        self.powerWattsHistory = powerWattsHistory; self.powerSystemWattsHistory = powerSystemWattsHistory
        self.diskReadHistory = diskReadHistory; self.diskWriteHistory = diskWriteHistory
        self.netRttHistory = netRttHistory
        self.packError = packError; self.ignoredProcessKeys = ignoredProcessKeys
        self.aiQuotasDisplay = aiQuotasDisplay
    }

    public var activeRunaways: [ProcessRow] {
        (snapshot.processes?.runaways ?? []).filter { !ignoredProcessKeys.contains($0.key) }
    }

    public var logicalCoreCount: Int {
        max(1, snapshot.cpu.perCoreBusy.isEmpty ? ProcessInfo.processInfo.processorCount : snapshot.cpu.perCoreBusy.count)
    }

    public var sentinelStateLabel: String {
        guard let procs = snapshot.processes else { return "UNAVAILABLE" }
        switch procs.status.freshness {
        case .permissionDenied, .unavailable:
            return "UNAVAILABLE"
        case .baseline:
            return "SAMPLING"
        case .live, .stale:
            if procs.isBaseline { return "SAMPLING" }
            if activeRunaways.contains(where: { $0.flag == .orphanCpu || $0.flag == .highCpu }) {
                return "RUNAWAY"
            }
            if activeRunaways.contains(where: { $0.flag == .wakeups }) {
                return "WAKEUPS"
            }
            return "NOMINAL"
        }
    }

    public var powerThermalStateLabel: String {
        guard let p = snapshot.power, p.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return p.thermalLevel.label.uppercased()
    }

    public var powerChargeStateLabel: String {
        guard let p = snapshot.power, p.status.freshness != .unavailable else { return "UNAVAILABLE" }
        if !p.hasBattery { return p.source == .ac ? "AC" : "UNAVAILABLE" }
        if p.isCharging { return "CHARGING" }
        if p.source == .battery || p.source == .ups { return "DISCHARGING" }
        if p.isCharged { return "CHARGED" }
        return "AC"
    }

    public var powerSourceLabel: String {
        guard let p = snapshot.power, p.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return p.source.label.uppercased()
    }

    public var powerLowPowerModeLabel: String {
        guard let p = snapshot.power, p.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return p.isLowPowerMode ? "ON" : "OFF"
    }

    public var diskHeadroomStateLabel: String {
        guard let d = snapshot.storage, d.status.freshness != .unavailable, d.spaceAvailable, let h = d.headroom else {
            return "UNAVAILABLE"
        }
        return h.label.uppercased()
    }

    public var aiQuotaStateLabel: String {
        guard let q = snapshot.aiQuotas else { return "UNAVAILABLE" }
        return q.burnState.label.uppercased()
    }

    public var netLinkStateLabel: String {
        guard let r = snapshot.networkRoute, r.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return r.linkState.label.uppercased()
    }

    public var netTunnelModeLabel: String {
        guard let r = snapshot.networkRoute, r.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return r.tunnelMode.rawValue.uppercased()
    }

    public var procAgentStateLabel: String {
        guard let a = snapshot.codingAgents else { return "UNAVAILABLE" }
        return a.fleetState.label.uppercased()
    }

    public var devBuildStateLabel: String {
        guard let d = snapshot.devPulse else { return "UNAVAILABLE" }
        return d.buildState.label.uppercased()
    }

    public var netListenerStateLabel: String {
        guard let p = snapshot.devPorts, p.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return p.state.label.uppercased()
    }

    public var netEgressStateLabel: String {
        guard let e = snapshot.egressAtlas, e.status.freshness != .unavailable else { return "UNAVAILABLE" }
        return e.state.label.uppercased()
    }

    public func domainHasSampled(_ metric: MetricID) -> Bool {
        let g = metric.group
        if g.contains(.aiQuotas) { return snapshot.aiQuotas != nil }
        if g.contains(.processes) { return snapshot.processes != nil }
        if g.contains(.power) { return snapshot.power != nil }
        if g.contains(.storage) || g.contains(.storagePurgeable) { return snapshot.storage != nil }
        if g.contains(.networkRoute) { return snapshot.networkRoute != nil }
        if g.contains(.codingAgents) { return snapshot.codingAgents != nil }
        if g.contains(.devPulse) { return snapshot.devPulse != nil }
        if g.contains(.devPorts) { return snapshot.devPorts != nil }
        if g.contains(.egressAtlas) { return snapshot.egressAtlas != nil }
        return true
    }

    public func shouldCollapsePanel(_ panel: CompiledPanel) -> Bool {
        guard let metric = panel.collapseWhenUnavailable else { return false }
        guard domainHasSampled(metric) else { return false }
        if metric == .aiQuotaState, let ai = snapshot.aiQuotas {
            // Collapse only when ai-quotas.json is genuinely absent; keep permission/parse diagnostics visible.
            return ai.status.freshness == .unavailable && ai.errorReason == nil
        }
        if case .state(let s) = resolveMetric(metric) {
            return s.caseInsensitiveCompare("UNAVAILABLE") == .orderedSame
        }
        return false
    }

    public func hiddenPanels(
        for pack: CompiledPack,
        among activePanelIDs: Set<String>? = nil,
        preserving previous: Set<String> = []
    ) -> Set<String> {
        var hidden = Set<String>()
        for (id, panel) in pack.panels {
            if let activePanelIDs, !activePanelIDs.contains(id) { continue }
            guard let metric = panel.collapseWhenUnavailable else { continue }
            if !domainHasSampled(metric) {
                if previous.contains(id) { hidden.insert(id) }
            } else if shouldCollapsePanel(panel) {
                hidden.insert(id)
            }
        }
        return hidden
    }

    public func resolveMetric(_ id: MetricID) -> MetricValue {
        let s = snapshot
        let cores = logicalCoreCount
        switch id {
        case .cpuTotal: return .number(s.cpu.totalBusy)
        case .cpuUser: return .number(s.cpu.user)
        case .cpuSystem: return .number(s.cpu.system)
        case .cpuCoreCount: return .number(Double(cores))
        case .cpuBusyCores: return .number(s.cpu.totalBusy * Double(cores))
        case .memoryUsedFraction: return .number(s.memory.usedFraction)
        case .memoryUsedBytes: return .number(Double(s.memory.usedBytes))
        case .memoryTotalBytes: return .number(Double(s.memory.totalBytes))
        case .memoryAppBytes: return .number(Double(s.memory.appBytes))
        case .memoryWiredBytes: return .number(Double(s.memory.wiredBytes))
        case .memoryCompressedBytes: return .number(Double(s.memory.compressedBytes))
        case .memorySwapUsedBytes: return .number(Double(s.memory.swapUsedBytes))
        case .networkRxRate: return .number(s.network.rxBytesPerSec)
        case .networkTxRate: return .number(s.network.txBytesPerSec)
        case .networkInterface: return .string(s.network.interfaceName)
        case .hostLoad1m: return .number(s.host.load1m)
        case .hostUptimeSec: return .number(s.host.uptimeSeconds)
        case .memoryPressure: return .state(s.memory.pressure.label.uppercased())
        case .procRunawayCount: return .number(Double(activeRunaways.count))
        case .procWakeupsTotal:
            guard let procs = s.processes, !procs.isBaseline,
                  procs.status.freshness == .live || procs.status.freshness == .stale else { return .unavailable }
            return .number(procs.totalPkgWakeupsPerSec)
        case .procSentinelState:
            return .state(sentinelStateLabel)
        case .procDeniedCount:
            guard let procs = s.processes else { return .unavailable }
            return .number(Double(procs.deniedCount))
        case .powerBatteryFraction:
            guard let p = s.power, p.status.freshness != .unavailable, let f = p.batteryFraction else { return .unavailable }
            return .number(f)
        case .powerBatteryHealth:
            guard let p = s.power, p.status.freshness != .unavailable, let h = p.batteryHealthFraction else { return .unavailable }
            return .number(h)
        case .powerCycleCount:
            guard let p = s.power, p.status.freshness != .unavailable, let c = p.cycleCount else { return .unavailable }
            return .number(Double(c))
        case .powerTimeRemainingSec:
            guard let p = s.power, p.status.freshness != .unavailable, let eta = p.timeRemainingSeconds else { return .unavailable }
            return .number(eta)
        case .powerWatts:
            guard let p = s.power, p.status.freshness != .unavailable, let w = p.batteryWatts else { return .unavailable }
            return .number(w)
        case .powerSystemWatts:
            guard let p = s.power, p.status.freshness != .unavailable, let sw = p.systemWatts else { return .unavailable }
            return .number(sw)
        case .powerAdapterWatts:
            guard let p = s.power, p.status.freshness != .unavailable, let aw = p.adapterWatts else { return .unavailable }
            return .number(aw)
        case .powerSleepLockCount:
            guard let p = s.power, p.status.freshness != .unavailable, p.assertionsAvailable else { return .unavailable }
            return .number(Double(p.totalSleepAssertionCount))
        case .powerSource:
            return .state(powerSourceLabel)
        case .powerChargeState:
            return .state(powerChargeStateLabel)
        case .powerThermalState:
            return .state(powerThermalStateLabel)
        case .powerLowPowerMode:
            return .state(powerLowPowerModeLabel)
        case .diskReadRate:
            guard let d = s.storage, d.status.freshness != .unavailable, d.ioAvailable, !d.isIOBaseline else { return .unavailable }
            return .number(d.readBytesPerSec)
        case .diskWriteRate:
            guard let d = s.storage, d.status.freshness != .unavailable, d.ioAvailable, !d.isIOBaseline else { return .unavailable }
            return .number(d.writeBytesPerSec)
        case .diskReadIops:
            guard let d = s.storage, d.status.freshness != .unavailable, d.ioAvailable, !d.isIOBaseline else { return .unavailable }
            return .number(d.readIOPS)
        case .diskWriteIops:
            guard let d = s.storage, d.status.freshness != .unavailable, d.ioAvailable, !d.isIOBaseline else { return .unavailable }
            return .number(d.writeIOPS)
        case .diskIops:
            guard let d = s.storage, d.status.freshness != .unavailable, d.ioAvailable, !d.isIOBaseline else { return .unavailable }
            return .number(d.totalIOPS)
        case .diskTotalBytes:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(Double(d.totalBytes))
        case .diskUsedBytes:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(Double(d.usedBytes))
        case .diskNonPurgeableUsedBytes:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(Double(d.nonPurgeableUsedBytes))
        case .diskFreeBytes:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(Double(d.freeBytes))
        case .diskPurgeableBytes:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable, let p = d.purgeableBytes else { return .unavailable }
            return .number(Double(p))
        case .diskAvailableBytes:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(Double(d.availableBytes))
        case .diskUsedFraction:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(d.usedFraction)
        case .diskFreeFraction:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(d.freeFraction)
        case .diskAvailableFraction:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .number(d.availableFraction)
        case .diskVolumeName:
            guard let d = s.storage, d.status.freshness != .unavailable, d.spaceAvailable else { return .unavailable }
            return .string(d.volumeName)
        case .diskHeadroomState:
            return .state(diskHeadroomStateLabel)
        case .aiQuotaState:
            return .state(aiQuotaStateLabel)
        case .aiMaxUsedFraction:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let v = q.maxUsedFraction else { return .unavailable }
            return .number(v)
        case .aiMaxPaceDelta:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let v = q.maxPaceDelta else { return .unavailable }
            return .number(v)
        case .aiHotCount:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale else { return .unavailable }
            return .number(Double(q.hotProviderCount))
        case .aiProviderCount:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale else { return .unavailable }
            return .number(Double(q.providers.count))
        case .aiTopProvider:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let name = q.topProviderName else { return .unavailable }
            return .string(name)
        case .aiTodayCostUsd:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let v = q.todayCostUsd else { return .unavailable }
            return .number(v)
        case .aiTodayTokens:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let v = q.todayTokens else { return .unavailable }
            return .number(v)
        case .aiCacheHitFraction:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let v = q.cacheHitFraction else { return .unavailable }
            return .number(v)
        case .aiFeedAgeSec:
            guard let q = s.aiQuotas, q.status.freshness == .live || q.status.freshness == .stale,
                  let v = q.feedAgeSeconds else { return .unavailable }
            return .number(v)
        case .netLinkState:
            return .state(netLinkStateLabel)
        case .netTunnelMode:
            return .state(netTunnelModeLabel)
        case .netHardwareKind:
            guard let r = s.networkRoute, r.status.freshness != .unavailable else { return .unavailable }
            return .string(r.hardwareKind)
        case .netVpnInterface:
            guard let r = s.networkRoute, r.status.freshness != .unavailable else { return .unavailable }
            if let svc = r.vpnServiceName, let iface = r.vpnInterface { return .string("\(iface) \(svc)") }
            if let iface = r.vpnInterface { return .string(iface) }
            return .string("none")
        case .netVpnCount:
            guard let r = s.networkRoute, r.status.freshness != .unavailable else { return .unavailable }
            return .number(Double(r.vpnCount))
        case .netDnsPrimary:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, let dns = r.primaryDns else { return .unavailable }
            return .string(dns)
        case .netDnsCount:
            guard let r = s.networkRoute, r.status.freshness != .unavailable else { return .unavailable }
            return .number(Double(r.dnsCount))
        case .netGateway:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, let gw = r.gateway else { return .unavailable }
            return .string(gw)
        case .netMtu:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, let mtu = r.mtu else { return .unavailable }
            return .number(Double(mtu))
        case .netLinkSpeedMbps:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, let spd = r.linkSpeedMbps else { return .unavailable }
            return .number(spd)
        case .netErrorsPerSec:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, !r.isErrorBaseline else { return .unavailable }
            return .number(r.errorsPerSec)
        case .netSessionRxBytes:
            guard let r = s.networkRoute, r.status.freshness != .unavailable else { return .unavailable }
            return .number(Double(r.sessionRxBytes))
        case .netSessionTxBytes:
            guard let r = s.networkRoute, r.status.freshness != .unavailable else { return .unavailable }
            return .number(Double(r.sessionTxBytes))
        case .netRttMs:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, r.linkState != .offline,
                  r.rttFreshness == .live, let v = r.rttMs else { return .unavailable }
            return .number(v)
        case .netJitterMs:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, r.linkState != .offline,
                  r.rttFreshness == .live, let v = r.jitterMs else { return .unavailable }
            return .number(v)
        case .netLossFraction:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, r.linkState != .offline,
                  r.rttFreshness == .live, let v = r.lossFraction else { return .unavailable }
            return .number(v)
        case .netRttTarget:
            guard let r = s.networkRoute, r.status.freshness != .unavailable, r.linkState != .offline,
                  r.rttFreshness == .live, let t = r.rttTarget else { return .unavailable }
            return .string(t)
        case .procAgentState:
            return .state(procAgentStateLabel)
        case .procAgentCount:
            guard let a = s.codingAgents, a.status.freshness == .live || a.status.freshness == .stale else { return .unavailable }
            return .number(Double(a.totalAgentCount))
        case .procAgentActiveCount:
            guard let a = s.codingAgents, a.status.freshness == .live || a.status.freshness == .stale else { return .unavailable }
            return .number(Double(a.activeCount))
        case .procAgentWaitingCount:
            guard let a = s.codingAgents, a.status.freshness == .live || a.status.freshness == .stale else { return .unavailable }
            return .number(Double(a.waitingCount))
        case .procAgentStalledCount:
            guard let a = s.codingAgents, a.status.freshness == .live || a.status.freshness == .stale else { return .unavailable }
            return .number(Double(a.stalledCount))
        case .procAgentBusyCores:
            guard let a = s.codingAgents, a.status.freshness == .live || a.status.freshness == .stale else { return .unavailable }
            return .number(a.totalBusyCores)
        case .procAgentMemBytes:
            guard let a = s.codingAgents, a.status.freshness == .live || a.status.freshness == .stale else { return .unavailable }
            return .number(Double(a.totalFootprintBytes))
        case .devBuildState:
            return .state(devBuildStateLabel)
        case .devBuildCount:
            guard let d = s.devPulse, d.status.freshness == .live || d.status.freshness == .stale else { return .unavailable }
            return .number(Double(d.totalBuildJobs))
        case .devBuildBusyCores:
            guard let d = s.devPulse, d.status.freshness == .live || d.status.freshness == .stale else { return .unavailable }
            return .number(d.totalBuildBusyCores)
        case .devContainerRuntime:
            guard let d = s.devPulse, d.feedFreshness == .live, let rt = d.containerRuntime else { return .unavailable }
            return .string(rt)
        case .devContainerCount:
            guard let d = s.devPulse, d.feedFreshness == .live, let c = d.runningContainers else { return .unavailable }
            return .number(Double(c))
        case .devContainerMemBytes:
            guard let d = s.devPulse, d.feedFreshness == .live, let m = d.containerMemBytes else { return .unavailable }
            return .number(Double(m))
        case .devWorktreeCount:
            guard let d = s.devPulse, d.feedFreshness == .live, let w = d.worktreeCount else { return .unavailable }
            return .number(Double(w))
        case .devDirtyWorktreeCount:
            guard let d = s.devPulse, d.feedFreshness == .live, let dw = d.dirtyWorktreeCount else { return .unavailable }
            return .number(Double(dw))
        case .netListenerState:
            return .state(netListenerStateLabel)
        case .netListenerCount:
            guard let p = s.devPorts, p.status.freshness == .live || p.status.freshness == .stale else { return .unavailable }
            return .number(Double(p.totalListenerCount))
        case .netLanExposedCount:
            guard let p = s.devPorts, p.status.freshness == .live || p.status.freshness == .stale else { return .unavailable }
            return .number(Double(p.lanExposedCount))
        case .netListenerClients:
            guard let p = s.devPorts, p.status.freshness == .live || p.status.freshness == .stale else { return .unavailable }
            return .number(Double(p.totalClientCount))
        case .netEgressState:
            return .state(netEgressStateLabel)
        case .netEgressFlowCount:
            guard let e = s.egressAtlas, e.status.freshness == .live || e.status.freshness == .stale else { return .unavailable }
            return .number(Double(e.totalFlowCount))
        case .netEgressEndpointCount:
            guard let e = s.egressAtlas, e.status.freshness == .live || e.status.freshness == .stale else { return .unavailable }
            return .number(Double(e.uniqueEndpointCount))
        case .netEgressRegionCount:
            guard let e = s.egressAtlas, e.status.freshness == .live || e.status.freshness == .stale else { return .unavailable }
            return .number(Double(e.regionCount))
        case .netEgressAnomalyCount:
            guard let e = s.egressAtlas, e.status.freshness == .live || e.status.freshness == .stale else { return .unavailable }
            return .number(Double(e.anomalyCount))
        default:
            return .unavailable
        }
    }

    public func resolveSeries(_ id: MetricID) -> [Double] {
        switch id {
        case .cpuHistory: return cpuHistory
        case .memoryHistory: return memoryHistory
        case .networkRxHistory: return netRxHistory
        case .networkTxHistory: return netTxHistory
        case .powerWattsHistory: return powerWattsHistory
        case .powerSystemWattsHistory: return powerSystemWattsHistory
        case .diskReadHistory: return diskReadHistory
        case .diskWriteHistory: return diskWriteHistory
        case .netRttHistory: return netRttHistory
        default: return []
        }
    }
}

public struct ProjectedBadge: Equatable, Sendable {
    public var text: String
    public var tone: TableTone
    public init(text: String, tone: TableTone) {
        self.text = text; self.tone = tone
    }
}

public struct ProjectedTableCell: Equatable, Sendable {
    public var text: String
    public var kind: TableColumnKind
    public var align: TextAlign
    public var tone: TableTone
    public var meterValue: Double?
    public var meterMarker: Double?
    public var meterSubValue: Double?
    public init(
        text: String, kind: TableColumnKind, align: TextAlign, tone: TableTone,
        meterValue: Double? = nil, meterMarker: Double? = nil, meterSubValue: Double? = nil
    ) {
        self.text = text; self.kind = kind; self.align = align; self.tone = tone
        self.meterValue = meterValue; self.meterMarker = meterMarker; self.meterSubValue = meterSubValue
    }
}

public struct ProjectedTableRow: Equatable, Sendable {
    public var cells: [ProjectedTableCell]
    public var highlightTone: TableTone?
    public var inlineBadge: ProjectedBadge?
    public var isMuted: Bool
    public init(cells: [ProjectedTableCell], highlightTone: TableTone? = nil, inlineBadge: ProjectedBadge? = nil, isMuted: Bool = false) {
        self.cells = cells; self.highlightTone = highlightTone; self.inlineBadge = inlineBadge; self.isMuted = isMuted
    }
}

public struct ProjectedTable: Equatable, Sendable {
    public var columns: [TableColumnSpec]
    public var rows: [ProjectedTableRow]
    public var statusMessage: String?
    public var statusTone: TableTone
    public init(columns: [TableColumnSpec], rows: [ProjectedTableRow], statusMessage: String? = nil, statusTone: TableTone = .muted) {
        self.columns = columns; self.rows = rows; self.statusMessage = statusMessage; self.statusTone = statusTone
    }
}

public enum TableProjector {
    public static func defaultColumns(for collection: CollectionID, availableWidthPt: Double) -> [TableColumnSpec] {
        let isWide = availableWidthPt >= 260
        switch collection {
        case .procTopCpu, .procTopMem:
            if isWide {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(52)),
                    TableColumnSpec(field: .cores, label: "CORES", align: .trailing, width: .pt(52)),
                    TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(52)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(50)),
                    TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(50)),
                ]
            }
        case .procTopWakeups:
            if isWide {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .pid, label: "PID", align: .trailing, width: .pt(48)),
                    TableColumnSpec(field: .wakeups, label: "WKUP", align: .trailing, width: .pt(58)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(50)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .wakeups, label: "WKUP", align: .trailing, width: .pt(56)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(48)),
                ]
            }
        case .procTopDisk:
            if isWide {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .diskRead, label: "RD/s", align: .trailing, width: .pt(66)),
                    TableColumnSpec(field: .diskWrite, label: "WR/s", align: .trailing, width: .pt(66)),
                    TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(52)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .diskRead, label: "RD/s", align: .trailing, width: .pt(62)),
                    TableColumnSpec(field: .diskWrite, label: "WR/s", align: .trailing, width: .pt(62)),
                ]
            }
        case .procRunaways:
            return [
                TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                TableColumnSpec(field: .flag, label: "STATE", kind: .pill, align: .leading, width: .pt(102)),
                TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(50)),
                TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(50)),
            ]
        case .procSentinel:
            if availableWidthPt >= 340 {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .pid, label: "PID", align: .trailing, width: .pt(48)),
                    TableColumnSpec(field: .flag, label: "STATE", kind: .pill, align: .leading, width: .pt(102)),
                    TableColumnSpec(field: .wakeups, label: "WKUP", align: .trailing, width: .pt(58)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(50)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .flag, label: "STATE", kind: .pill, align: .leading, width: .pt(96)),
                    TableColumnSpec(field: .wakeups, label: "WKUP", align: .trailing, width: .pt(56)),
                ]
            }
        case .powerSleepAssertions:
            if availableWidthPt >= 320 {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .assertionType, label: "LOCK", kind: .pill, align: .leading, width: .pt(80)),
                    TableColumnSpec(field: .reason, label: "REASON", align: .leading, width: .fr(1.2)),
                    TableColumnSpec(field: .age, label: "HELD", align: .trailing, width: .pt(48)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .assertionType, label: "LOCK", kind: .pill, align: .leading, width: .pt(76)),
                    TableColumnSpec(field: .age, label: "HELD", align: .trailing, width: .pt(46)),
                ]
            }
        case .aiQuotas:
            if availableWidthPt >= 380 {
                return [
                    TableColumnSpec(field: .name, label: "PROVIDER", align: .leading, width: .fr(1.4)),
                    TableColumnSpec(field: .window, label: "WIN", align: .leading, width: .pt(32)),
                    TableColumnSpec(field: .quotaBar, label: "USAGE", kind: .meter, align: .leading, width: .fr(0.85)),
                    TableColumnSpec(field: .usedPct, label: "USED", align: .trailing, width: .pt(40)),
                    TableColumnSpec(field: .pace, label: "PACE", kind: .pill, align: .leading, width: .pt(78)),
                    TableColumnSpec(field: .reset, label: "RESET", align: .trailing, width: .pt(54)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "PROVIDER", align: .leading, width: .fr(1.3)),
                    TableColumnSpec(field: .quotaBar, label: "USAGE", kind: .meter, align: .leading, width: .fr(0.8)),
                    TableColumnSpec(field: .pace, label: "PACE", kind: .pill, align: .leading, width: .pt(74)),
                    TableColumnSpec(field: .reset, label: "RESET", align: .trailing, width: .pt(50)),
                ]
            }
        case .procAgents:
            if availableWidthPt >= 360 {
                return [
                    TableColumnSpec(field: .agent, label: "AGENT", align: .leading, width: .pt(78)),
                    TableColumnSpec(field: .worktree, label: "WORKTREE", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .agentState, label: "STATE", kind: .pill, align: .leading, width: .pt(80)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(52)),
                    TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(52)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .agent, label: "AGENT", align: .leading, width: .pt(72)),
                    TableColumnSpec(field: .worktree, label: "WORKTREE", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .agentState, label: "STATE", kind: .pill, align: .leading, width: .pt(74)),
                    TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(48)),
                ]
            }
        case .devBuilds:
            if availableWidthPt >= 340 {
                return [
                    TableColumnSpec(field: .toolchain, label: "TOOLCHAIN", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .repo, label: "REPO", align: .leading, width: .fr(0.9)),
                    TableColumnSpec(field: .buildState, label: "STATE", kind: .pill, align: .leading, width: .pt(56)),
                    TableColumnSpec(field: .cpuPct, label: "CPU", align: .trailing, width: .pt(50)),
                    TableColumnSpec(field: .elapsed, label: "ELAPSED", align: .trailing, width: .pt(56)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .toolchain, label: "TOOLCHAIN", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .repo, label: "REPO", align: .leading, width: .fr(0.8)),
                    TableColumnSpec(field: .buildState, label: "STATE", kind: .pill, align: .leading, width: .pt(52)),
                    TableColumnSpec(field: .elapsed, label: "TIME", align: .trailing, width: .pt(50)),
                ]
            }
        case .netListeners:
            if availableWidthPt >= 350 {
                return [
                    TableColumnSpec(field: .port, label: "PORT", align: .leading, width: .pt(56)),
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .bindAddr, label: "BIND", kind: .pill, align: .leading, width: .pt(96)),
                    TableColumnSpec(field: .clients, label: "CLI", align: .trailing, width: .pt(40)),
                    TableColumnSpec(field: .mem, label: "MEM", align: .trailing, width: .pt(52)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .port, label: "PORT", align: .leading, width: .pt(54)),
                    TableColumnSpec(field: .name, label: "PROCESS", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .bindAddr, label: "BIND", kind: .pill, align: .leading, width: .pt(90)),
                    TableColumnSpec(field: .clients, label: "CLI", align: .trailing, width: .pt(36)),
                ]
            }
        case .netEgressFlows:
            if availableWidthPt >= 380 {
                return [
                    TableColumnSpec(field: .name, label: "APP", align: .leading, width: .pt(96)),
                    TableColumnSpec(field: .endpoint, label: "ENDPOINT", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .region, label: "REGION", kind: .pill, align: .leading, width: .pt(72)),
                    TableColumnSpec(field: .remotePort, label: "PORT", align: .trailing, width: .pt(52)),
                    TableColumnSpec(field: .flows, label: "CNT", align: .trailing, width: .pt(32)),
                ]
            } else {
                return [
                    TableColumnSpec(field: .name, label: "APP", align: .leading, width: .pt(84)),
                    TableColumnSpec(field: .endpoint, label: "ENDPOINT", align: .leading, width: .fr(1)),
                    TableColumnSpec(field: .region, label: "REGION", kind: .pill, align: .leading, width: .pt(68)),
                    TableColumnSpec(field: .remotePort, label: "PORT", align: .trailing, width: .pt(48)),
                ]
            }
        }
    }

    public static func resolveColumnPixelWidths(columns: [TableColumnSpec], totalPx: Int, gapPx: Int, scale: Double) -> [Int] {
        guard !columns.isEmpty else { return [] }
        guard totalPx > 0 else { return Array(repeating: 0, count: columns.count) }
        let safeScale = (scale.isFinite && scale > 0) ? scale : 1.0
        let gapSlots = max(0, columns.count - 1)
        let effectiveGap = gapSlots > 0 ? min(max(0, gapPx), max(0, (totalPx - columns.count) / gapSlots)) : 0
        let totalGap = effectiveGap * gapSlots
        let usableInt = max(0, totalPx - totalGap)
        guard usableInt >= columns.count else {
            // Ultra-narrow fallback: distribute at most totalPx across columns (1px each until exhausted).
            return (0..<columns.count).map { $0 < totalPx ? 1 : 0 }
        }
        let usable = Double(usableInt)

        var fixedTotal = 0.0
        var frWeights: [Double] = []
        var maxFr = 0.0
        for col in columns {
            switch col.width {
            case .pt(let pt):
                let clampedPt = (pt.isFinite && pt > 0) ? min(pt, 1_000_000) : 0
                fixedTotal += clampedPt * safeScale
                frWeights.append(0)
            case .fr(let f):
                let safeF = (f.isFinite && f > 0) ? f : 0
                frWeights.append(safeF)
                if safeF > maxFr { maxFr = safeF }
            }
        }
        // Normalize .fr weights by maxFr so extreme weights (e.g. 1e308fr) never overflow Double.
        let normFr = frWeights.map { maxFr > 0 ? ($0 / maxFr) : 0 }
        let normFrSum = normFr.reduce(0, +)
        let frCount = normFr.filter { $0 > 0 }.count

        let fixedBudget: Double
        let frBudget: Double
        if fixedTotal > usable && fixedTotal > 0 {
            if frCount > 0 {
                frBudget = min(usable * 0.45, Double(frCount) * usable * 0.15)
                fixedBudget = max(0, usable - frBudget)
            } else {
                frBudget = 0
                fixedBudget = usable
            }
        } else {
            fixedBudget = fixedTotal
            frBudget = max(0, usable - fixedTotal)
        }

        var widths: [Int] = []
        widths.reserveCapacity(columns.count)
        for (i, col) in columns.enumerated() {
            let raw: Double
            switch col.width {
            case .pt(let pt):
                let clampedPt = (pt.isFinite && pt > 0) ? min(pt, 1_000_000) : 0
                let px = clampedPt * safeScale
                raw = fixedTotal > 0 ? fixedBudget * (px / fixedTotal) : 0
            case .fr:
                raw = normFrSum > 0 ? frBudget * (normFr[i] / normFrSum) : 0
            }
            let safePx = raw.isFinite ? max(1, Int(raw.rounded(.down))) : 1
            widths.append(safePx)
        }

        // Clamp any rounding excess from largest columns so sum(widths) <= usableInt.
        var excess = widths.reduce(0, +) - usableInt
        while excess > 0 {
            guard let maxIdx = widths.indices.max(by: { widths[$0] < widths[$1] }), widths[maxIdx] > 1 else { break }
            let trim = min(excess, widths[maxIdx] - 1)
            widths[maxIdx] -= trim
            excess -= trim
        }
        return widths
    }

    /// Chooses the best `.text` column index to host an inline badge (e.g. `PARTIAL` or runaway tag).
    /// Prefers column 0 if it is `.text` and fits; otherwise picks the widest `.text` column that fits,
    /// returning `nil` only when no column has room (caller can fall back to the table header bar).
    public static func inlineBadgeColumnIndex(
        columns: [TableColumnSpec],
        colWidths: [Int],
        badgeWidthPx: Int,
        gapPx: Int,
        minTextPx: Int
    ) -> Int? {
        let minRequired = badgeWidthPx + gapPx + minTextPx
        if !columns.isEmpty, !colWidths.isEmpty, columns[0].kind == .text, colWidths[0] >= minRequired {
            return 0
        }
        var bestIdx: Int?
        var bestWidth = minRequired - 1
        for i in 0..<min(columns.count, colWidths.count) where columns[i].kind == .text {
            if colWidths[i] > bestWidth {
                bestWidth = colWidths[i]
                bestIdx = i
            }
        }
        return bestIdx
    }

    /// Pixel-exact vertical geometry shared between `SurfaceRenderer.renderTable` and `PeekHitMap`.
    public struct TableRowLayout: Equatable, Sendable {
        public var divY: Int
        public var bodyTop: Int
        public var rowHeightPx: Int
        public var bodyCellHeightPx: Int
        public init(divY: Int, bodyTop: Int, rowHeightPx: Int, bodyCellHeightPx: Int) {
            self.divY = divY
            self.bodyTop = bodyTop
            self.rowHeightPx = rowHeightPx
            self.bodyCellHeightPx = bodyCellHeightPx
        }
    }

    public static func computeRowLayout(
        slotPixelHeight: Int,
        scale: Double,
        rows: Int,
        hdrCellHeightPx: Int,
        bodyCellHeightPx: Int
    ) -> TableRowLayout {
        let divY = hdrCellHeightPx + Int(3.0 * scale)
        let bodyTop = divY + Int(5.0 * scale)
        let availH = max(1, slotPixelHeight - bodyTop)
        let rowH = max(bodyCellHeightPx + Int(4.0 * scale), min(Int(24.0 * scale), availH / max(1, rows)))
        return TableRowLayout(divY: divY, bodyTop: bodyTop, rowHeightPx: rowH, bodyCellHeightPx: bodyCellHeightPx)
    }

    // MARK: - Shared Visible Row Slices (Renderer & HitMap Single Source of Truth)

    public static func visibleProcessRows(widget: CompiledWidget, collection: CollectionID, frame: TelemetryFrame) -> [ProcessRow] {
        guard let procs = frame.snapshot.processes,
              procs.status.freshness == .live || procs.status.freshness == .stale,
              !procs.isBaseline else { return [] }
        let isStale = procs.status.freshness == .stale
        let showOther = (collection == .procTopCpu) && (procs.otherCpuPercent ?? 0) >= 0.5
        let rowBudget = max(1, widget.rows - (showOther ? 1 : 0) - (isStale ? 1 : 0))
        let activeRunaways = frame.activeRunaways
        switch collection {
        case .procTopCpu:
            var seen = Set<ProcessKey>()
            var combined: [ProcessRow] = []
            for r in activeRunaways where seen.insert(r.key).inserted { combined.append(r) }
            for r in procs.topCpu where seen.insert(r.key).inserted { combined.append(r) }
            return Array(combined.prefix(rowBudget))
        case .procTopMem:
            return Array(procs.topMem.prefix(rowBudget))
        case .procTopWakeups:
            return Array(procs.topWakeups.prefix(rowBudget))
        case .procTopDisk:
            return Array(procs.topDisk.prefix(rowBudget))
        case .procRunaways:
            return Array(activeRunaways.prefix(rowBudget))
        case .procSentinel:
            var seen = Set<ProcessKey>()
            var combined: [ProcessRow] = []
            for r in activeRunaways where seen.insert(r.key).inserted { combined.append(r) }
            for r in procs.topWakeups where seen.insert(r.key).inserted { combined.append(r) }
            return Array(combined.prefix(rowBudget))
        default:
            return []
        }
    }

    public static func visibleSleepAssertions(widget: CompiledWidget, frame: TelemetryFrame) -> [SleepAssertionRow] {
        guard let power = frame.snapshot.power,
              power.status.freshness != .unavailable,
              power.assertionsAvailable else { return [] }
        let isStale = power.status.freshness == .stale
        let rowBudget = max(1, widget.rows - (isStale ? 1 : 0))
        return Array(power.sleepAssertions.prefix(rowBudget))
    }

    public static func visibleAIQuotaRows(widget: CompiledWidget, frame: TelemetryFrame) -> [AIQuotaProviderRow] {
        guard let quotas = frame.snapshot.aiQuotas,
              quotas.status.freshness == .live || quotas.status.freshness == .stale else { return [] }
        let isStale = quotas.status.freshness == .stale
        let hasFooter = isStale || quotas.todayCostUsd != nil || quotas.todayTokens != nil || quotas.cacheHitFraction != nil
        let rowBudget = max(1, widget.rows - (hasFooter ? 1 : 0))
        return Array(quotas.providers.prefix(rowBudget))
    }

    public static func visibleCodingAgentRows(widget: CompiledWidget, frame: TelemetryFrame) -> [CodingAgentRow] {
        guard let fleet = frame.snapshot.codingAgents,
              fleet.status.freshness == .live || fleet.status.freshness == .stale,
              fleet.fleetState != .sampling else { return [] }
        let isStale = fleet.status.freshness == .stale
        let hasFooter = isStale || fleet.feedFreshness == .permissionDenied
        let rowBudget = max(1, widget.rows - (hasFooter ? 1 : 0))
        return Array(fleet.agents.prefix(rowBudget))
    }

    public static func visibleDevBuildRows(widget: CompiledWidget, frame: TelemetryFrame) -> [DevBuildRow] {
        guard let pulse = frame.snapshot.devPulse,
              pulse.status.freshness == .live || pulse.status.freshness == .stale,
              pulse.buildState != .sampling else { return [] }
        let isStale = pulse.status.freshness == .stale
        let rowBudget = max(1, widget.rows - (isStale ? 1 : 0))
        return Array(pulse.builds.prefix(rowBudget))
    }

    public static func visibleDevPortRows(widget: CompiledWidget, frame: TelemetryFrame) -> [DevPortRow] {
        guard let ports = frame.snapshot.devPorts,
              ports.status.freshness != .unavailable else { return [] }
        let isStale = ports.status.freshness == .stale
        let hasFooter = isStale || ports.truncated
        let rowBudget = max(1, widget.rows - (hasFooter ? 1 : 0))
        return Array(ports.listeners.prefix(rowBudget))
    }

    public static func visibleEgressFlowRows(widget: CompiledWidget, frame: TelemetryFrame) -> [EgressFlowRow] {
        guard let atlas = frame.snapshot.egressAtlas,
              atlas.status.freshness != .unavailable else { return [] }
        let isStale = atlas.status.freshness == .stale
        let hasFooter = isStale || atlas.truncated
        let rowBudget = max(1, widget.rows - (hasFooter ? 1 : 0))
        return Array(atlas.flows.prefix(rowBudget))
    }

    public static func project(widget: CompiledWidget, availableWidthPt: Double, frame: TelemetryFrame) -> ProjectedTable {
        let collection = widget.bind.first?.collectionID ?? .procTopCpu
        let columns = widget.tableColumns ?? defaultColumns(for: collection, availableWidthPt: availableWidthPt)
        let prefix = widget.prefix ?? ""

        if collection == .powerSleepAssertions {
            return projectSleepAssertions(widget: widget, columns: columns, prefix: prefix, frame: frame)
        }
        if collection == .aiQuotas {
            return projectAIQuotas(widget: widget, columns: columns, prefix: prefix, frame: frame)
        }
        if collection == .procAgents {
            return projectCodingAgents(widget: widget, columns: columns, prefix: prefix, frame: frame)
        }
        if collection == .devBuilds {
            return projectDevBuilds(widget: widget, columns: columns, prefix: prefix, frame: frame)
        }
        if collection == .netListeners {
            return projectDevPorts(widget: widget, columns: columns, prefix: prefix, frame: frame)
        }
        if collection == .netEgressFlows {
            return projectEgressFlows(widget: widget, columns: columns, prefix: prefix, frame: frame)
        }

        let coreCount = Double(frame.logicalCoreCount)

        guard let procs = frame.snapshot.processes else {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Waiting for processes...", statusTone: .muted)
        }
        if procs.status.freshness == .permissionDenied {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Process inspection restricted", statusTone: .warning)
        }
        if procs.status.freshness == .unavailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Process telemetry unavailable", statusTone: .warning)
        }
        if procs.isBaseline || procs.status.freshness == .baseline {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Sampling processes...", statusTone: .muted)
        }

        let isStale = procs.status.freshness == .stale
        let hasFlagColumn = columns.contains { $0.field == .flag }
        let showOther = (collection == .procTopCpu) && (procs.otherCpuPercent ?? 0) >= 0.5
        let ordered = visibleProcessRows(widget: widget, collection: collection, frame: frame)

        var projectedRows: [ProjectedTableRow] = []
        for row in ordered {
            let isFlagged = row.flag != .none && !frame.ignoredProcessKeys.contains(row.key)
            let highlightTone: TableTone? = isFlagged ? (row.flag == .wakeups ? .warning : .critical) : nil
            let inlineBadge: ProjectedBadge? = (!hasFlagColumn && isFlagged)
                ? ProjectedBadge(text: formatRunawayTag(row), tone: row.flag == .wakeups ? .warning : .critical)
                : nil

            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .name:
                    return ProjectedTableCell(text: "\(prefix)\(row.name)", kind: col.kind, align: col.align, tone: .neutral)
                case .pid:
                    return ProjectedTableCell(text: String(row.key.pid), kind: col.kind, align: col.align, tone: .muted)
                case .cpuPct:
                    let macPct = row.cpuPercent / coreCount
                    let tone: TableTone = macPct >= 25 ? .critical : (macPct >= 10 ? .warning : .neutral)
                    return ProjectedTableCell(text: formatFixed(macPct, digits: 1) + "%", kind: col.kind, align: col.align, tone: tone)
                case .cores:
                    let coresVal = row.cpuPercent / 100.0
                    let text = formatFixed(coresVal, digits: coresVal >= 10 ? 1 : 2) + "c"
                    return ProjectedTableCell(text: text, kind: col.kind, align: col.align, tone: coresVal >= 1.0 ? .warning : .neutral)
                case .mem:
                    return ProjectedTableCell(text: formatBytes(Double(row.footprintBytes)), kind: col.kind, align: col.align, tone: .neutral)
                case .wakeups:
                    let tone: TableTone = row.pkgWakeupsPerSec >= 300 ? .critical : (row.pkgWakeupsPerSec >= 120 ? .warning : .muted)
                    return ProjectedTableCell(text: formatPerSec(row.pkgWakeupsPerSec), kind: col.kind, align: col.align, tone: tone)
                case .diskRead:
                    let v = row.diskReadBytesPerSec
                    let tone: TableTone = v >= 104_857_600 ? .critical : (v >= 10_485_760 ? .warning : (v > 0 ? .neutral : .muted))
                    return ProjectedTableCell(text: v > 0 ? formatRate(v) : "--", kind: col.kind, align: col.align, tone: tone)
                case .diskWrite:
                    let v = row.diskWriteBytesPerSec
                    let tone: TableTone = v >= 104_857_600 ? .critical : (v >= 10_485_760 ? .warning : (v > 0 ? .neutral : .muted))
                    return ProjectedTableCell(text: v > 0 ? formatRate(v) : "--", kind: col.kind, align: col.align, tone: tone)
                case .flag:
                    if isFlagged {
                        return ProjectedTableCell(text: formatRunawayTag(row), kind: col.kind, align: col.align, tone: row.flag == .wakeups ? .warning : .critical)
                    } else if row.pkgWakeupsPerSec >= 300 {
                        return ProjectedTableCell(text: "HIGH WKUP", kind: col.kind, align: col.align, tone: .warning)
                    } else {
                        return ProjectedTableCell(text: "OK", kind: col.kind, align: col.align, tone: .ok)
                    }
                case .hotFor:
                    let hot = max(row.observedHotSeconds, row.flag == .orphanCpu ? row.awakeAgeSeconds : 0)
                    let text = hot >= 1 ? formatShortDuration(hot) : "--"
                    return ProjectedTableCell(text: text, kind: col.kind, align: col.align, tone: hot >= 60 ? .warning : .muted)
                case .assertionType, .reason, .age, .window, .quotaBar, .usedPct, .pace, .reset, .agent, .worktree, .agentState, .toolchain, .repo, .buildState, .elapsed, .port, .bindAddr, .clients, .endpoint, .region, .remotePort, .proto, .flows:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            projectedRows.append(ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: inlineBadge, isMuted: false))
        }

        if showOther, let other = procs.otherCpuPercent {
            let macPct = other / coreCount
            let coresVal = other / 100.0
            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .name: return ProjectedTableCell(text: "\(prefix)system / unattributed", kind: .text, align: col.align, tone: .muted)
                case .cpuPct: return ProjectedTableCell(text: formatFixed(macPct, digits: 1) + "%", kind: .text, align: col.align, tone: .muted)
                case .cores: return ProjectedTableCell(text: formatFixed(coresVal, digits: coresVal >= 10 ? 1 : 2) + "c", kind: .text, align: col.align, tone: .muted)
                case .mem: return ProjectedTableCell(text: "sys", kind: .text, align: col.align, tone: .muted)
                default: return ProjectedTableCell(text: "--", kind: .text, align: col.align, tone: .muted)
                }
            }
            projectedRows.append(ProjectedTableRow(cells: cells, highlightTone: nil, inlineBadge: nil, isMuted: true))
        }

        if projectedRows.isEmpty {
            if isStale {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Stale process snapshot", statusTone: .warning)
            }
            switch collection {
            case .procRunaways:
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)NOMINAL · No active runaways", statusTone: .ok)
            case .procSentinel:
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)NOMINAL · 0 idle wakeups/s", statusTone: .ok)
            case .procTopWakeups:
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)0 idle wakeups/s observed", statusTone: .muted)
            case .procTopDisk:
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)0 user-process disk I/O observed", statusTone: .muted)
            default:
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)No process rows", statusTone: .muted)
            }
        }

        let staleNote: String? = isStale ? "\(prefix)Stale process snapshot" : nil
        return ProjectedTable(columns: columns, rows: projectedRows, statusMessage: staleNote, statusTone: .warning)
    }

    private static func projectSleepAssertions(
        widget: CompiledWidget, columns: [TableColumnSpec], prefix: String, frame: TelemetryFrame
    ) -> ProjectedTable {
        guard let power = frame.snapshot.power else {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Waiting for power telemetry...", statusTone: .muted)
        }
        if power.status.freshness == .unavailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Power telemetry unavailable", statusTone: .warning)
        }
        if !power.assertionsAvailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Sleep assertions unavailable", statusTone: .warning)
        }
        let isStale = power.status.freshness == .stale
        let rows = visibleSleepAssertions(widget: widget, frame: frame)

        if rows.isEmpty {
            if isStale {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Stale power snapshot", statusTone: .warning)
            }
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)CLEAR · No active sleep locks", statusTone: .ok)
        }

        let projectedRows: [ProjectedTableRow] = rows.map { row in
            let scopeTone: TableTone
            let highlightTone: TableTone?
            switch row.scope {
            case .hardSystem:
                scopeTone = .critical; highlightTone = .critical
            case .display:
                scopeTone = .warning; highlightTone = .warning
            case .system:
                scopeTone = .accent; highlightTone = nil
            case .disk:
                scopeTone = .muted; highlightTone = nil
            }
            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .name:
                    return ProjectedTableCell(text: "\(prefix)\(row.processName)", kind: col.kind, align: col.align, tone: .neutral)
                case .pid:
                    return ProjectedTableCell(text: String(row.pid), kind: col.kind, align: col.align, tone: .muted)
                case .assertionType:
                    return ProjectedTableCell(text: row.scope.pillLabel, kind: col.kind, align: col.align, tone: scopeTone)
                case .reason:
                    return ProjectedTableCell(text: row.assertionName, kind: col.kind, align: col.align, tone: .muted)
                case .age:
                    let text = row.ageSeconds.map(formatShortDuration) ?? "--"
                    return ProjectedTableCell(text: text, kind: col.kind, align: col.align, tone: .muted)
                default:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            return ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: nil, isMuted: false)
        }

        let staleNote: String? = isStale ? "\(prefix)Stale power snapshot" : nil
        return ProjectedTable(columns: columns, rows: projectedRows, statusMessage: staleNote, statusTone: .warning)
    }

    private static func projectAIQuotas(
        widget: CompiledWidget, columns: [TableColumnSpec], prefix: String, frame: TelemetryFrame
    ) -> ProjectedTable {
        let showRemaining = frame.aiQuotasDisplay == .remaining
        let displayColumns: [TableColumnSpec] = showRemaining ? columns.map { col in
            if col.field == .usedPct && col.label == "USED" {
                return TableColumnSpec(field: col.field, label: "LEFT", kind: col.kind, align: col.align, width: col.width)
            }
            if col.field == .quotaBar && col.label == "USAGE" {
                return TableColumnSpec(field: col.field, label: "REMAINING", kind: col.kind, align: col.align, width: col.width)
            }
            return col
        } : columns

        guard let quotas = frame.snapshot.aiQuotas else {
            return ProjectedTable(columns: displayColumns, rows: [], statusMessage: "\(prefix)Waiting for AI quota feed...", statusTone: .muted)
        }
        if quotas.status.freshness == .permissionDenied {
            let reason = quotas.errorReason ?? "chmod 700 feeds/"
            return ProjectedTable(columns: displayColumns, rows: [], statusMessage: "\(prefix)FEED BLOCKED · \(reason)", statusTone: .warning)
        }
        if quotas.status.freshness == .unavailable {
            if let reason = quotas.errorReason, !reason.isEmpty {
                return ProjectedTable(columns: displayColumns, rows: [], statusMessage: "\(prefix)FEED INVALID · \(reason)", statusTone: .warning)
            }
            return ProjectedTable(columns: displayColumns, rows: [], statusMessage: "\(prefix)NO FEED · ai-quotas.json not found", statusTone: .muted)
        }

        let isStale = quotas.status.freshness == .stale
        var footerParts: [String] = []
        if isStale {
            let ageStr = quotas.feedAgeSeconds.map { "\(formatDuration($0)) ago" } ?? "expired"
            footerParts.append("STALE (\(ageStr))")
        }
        if let cost = quotas.todayCostUsd { footerParts.append("TODAY \(formatUSD(cost))") }
        if let toks = quotas.todayTokens { footerParts.append("\(formatCompactCount(toks)) TOK") }
        if let cache = quotas.cacheHitFraction { footerParts.append("\(Int((cache * 100).rounded()))% CACHE") }
        let footer: String? = footerParts.isEmpty ? nil : "\(prefix)\(footerParts.joined(separator: " · "))"
        let footerTone: TableTone = isStale ? .warning : .muted

        let items = visibleAIQuotaRows(widget: widget, frame: frame)
        if items.isEmpty {
            return ProjectedTable(
                columns: displayColumns, rows: [],
                statusMessage: footer ?? "\(prefix)No providers in ai-quotas.json",
                statusTone: isStale ? .warning : .muted
            )
        }

        let projectedRows: [ProjectedTableRow] = items.map { row in
            let barTone: TableTone
            switch row.paceLevel {
            case .critical: barTone = .critical
            case .hot: barTone = .warning
            case .elevated: barTone = .warning
            case .onPace: barTone = .accent
            case .cool: barTone = .ok
            }

            let paceText: String
            let paceTone: TableTone
            switch row.status {
            case .exhausted:
                paceText = "EXHAUSTED"; paceTone = .critical
            case .relogin:
                paceText = "RELOGIN"; paceTone = .critical
            case .error:
                paceText = "ERROR"; paceTone = .critical
            case .degraded:
                paceText = "DEGRADED"; paceTone = row.paceLevel == .critical ? .critical : .warning
            case .ok:
                if let delta = row.paceDelta {
                    switch row.paceLevel {
                    case .critical:
                        paceText = "LIMIT"; paceTone = .critical
                    case .hot:
                        paceText = delta > 0.22 ? "\(formatSignedPct0(delta)) HOT" : "HIGH"
                        paceTone = .warning
                    case .elevated:
                        paceText = "\(formatSignedPct0(delta)) AHEAD"; paceTone = .warning
                    case .cool:
                        paceText = "\(formatSignedPct0(delta)) COOL"; paceTone = .ok
                    case .onPace:
                        paceText = "ON PACE"; paceTone = .ok
                    }
                } else if let rem = row.remainingUsd {
                    paceText = "\(formatUSD(rem)) LEFT"
                    paceTone = row.paceLevel == .critical ? .critical : (row.paceLevel == .hot ? .warning : .accent)
                } else {
                    paceText = row.paceLevel == .critical ? "LIMIT" : (row.paceLevel == .hot ? "HIGH" : "OK")
                    paceTone = row.paceLevel == .critical ? .critical : (row.paceLevel == .hot ? .warning : .ok)
                }
            }

            let highlightTone: TableTone?
            if isStale {
                highlightTone = nil
            } else if row.paceLevel == .critical {
                highlightTone = .critical
            } else if row.paceLevel == .hot {
                highlightTone = .warning
            } else {
                highlightTone = nil
            }

            let resetText: String
            if let sec = row.resetInSeconds {
                resetText = formatResetDuration(sec)
            } else if let lbl = row.resetLabel, !lbl.isEmpty {
                resetText = lbl
            } else if let rem = row.remainingUsd {
                resetText = formatUSD(rem)
            } else {
                resetText = "--"
            }

            let displayFrac = showRemaining ? max(0.0, 1.0 - row.usedFraction) : row.usedFraction
            let displayMarker = row.elapsedFraction.map { showRemaining ? max(0.0, 1.0 - $0) : $0 }
            let displaySub = row.weeklyUsedFraction.map { showRemaining ? max(0.0, 1.0 - $0) : $0 }

            let cells = displayColumns.map { col -> ProjectedTableCell in
                switch col.field {
                case .name:
                    return ProjectedTableCell(text: "\(prefix)\(row.name)", kind: col.kind, align: col.align, tone: .neutral)
                case .window:
                    return ProjectedTableCell(text: row.window.isEmpty ? "--" : row.window, kind: col.kind, align: col.align, tone: .muted)
                case .quotaBar:
                    let pct = "\(Int((displayFrac * 100).rounded()))%"
                    return ProjectedTableCell(
                        text: pct, kind: col.kind, align: col.align, tone: isStale ? .muted : barTone,
                        meterValue: displayFrac,
                        meterMarker: displayMarker,
                        meterSubValue: displaySub
                    )
                case .usedPct:
                    let pct = "\(Int((displayFrac * 100).rounded()))%"
                    let tone: TableTone = row.usedFraction >= 0.95 ? .critical : (row.usedFraction >= 0.82 ? .warning : .neutral)
                    return ProjectedTableCell(text: pct, kind: col.kind, align: col.align, tone: tone)
                case .pace:
                    return ProjectedTableCell(text: paceText, kind: col.kind, align: col.align, tone: isStale ? .muted : paceTone)
                case .reset:
                    return ProjectedTableCell(text: resetText, kind: col.kind, align: col.align, tone: .muted)
                default:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            return ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: nil, isMuted: isStale)
        }

        return ProjectedTable(columns: displayColumns, rows: projectedRows, statusMessage: footer, statusTone: footerTone)
    }

    private static func projectCodingAgents(
        widget: CompiledWidget, columns: [TableColumnSpec], prefix: String, frame: TelemetryFrame
    ) -> ProjectedTable {
        guard let fleet = frame.snapshot.codingAgents else {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Waiting for coding agents...", statusTone: .muted)
        }
        if fleet.status.freshness == .permissionDenied {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Process inspection restricted", statusTone: .warning)
        }
        if fleet.status.freshness == .unavailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Coding agent telemetry unavailable", statusTone: .warning)
        }
        if fleet.status.freshness == .baseline || fleet.fleetState == .sampling {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Sampling coding agents...", statusTone: .muted)
        }

        let isStale = fleet.status.freshness == .stale
        let items = visibleCodingAgentRows(widget: widget, frame: frame)
        if items.isEmpty {
            if isStale {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Stale agent snapshot", statusTone: .warning)
            }
            if fleet.feedFreshness == .permissionDenied {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)agent-events.json rejected (check 0700/0600)", statusTone: .warning)
            }
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)CLEAR · No active coding agents", statusTone: .ok)
        }

        let coreCount = Double(frame.logicalCoreCount)
        let projectedRows: [ProjectedTableRow] = items.map { row in
            let stateTone: TableTone
            let highlightTone: TableTone?
            switch row.state {
            case .approval, .error, .stalled:
                stateTone = .critical; highlightTone = isStale ? nil : .critical
            case .input:
                stateTone = .warning; highlightTone = isStale ? nil : .warning
            case .running, .active:
                stateTone = .ok; highlightTone = nil
            case .waiting:
                stateTone = .accent; highlightTone = nil
            case .idle:
                stateTone = .muted; highlightTone = nil
            }
            let worktreeDisplay: String
            if row.source == .hook, let tool = row.hookToolName, !tool.isEmpty,
               (row.state == .approval || row.state == .running || row.state == .error) {
                worktreeDisplay = "\(row.worktree) · \(tool)"
            } else {
                worktreeDisplay = row.worktree
            }
            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .agent:
                    return ProjectedTableCell(text: "\(prefix)\(row.displayAgent)", kind: col.kind, align: col.align, tone: .neutral)
                case .worktree:
                    return ProjectedTableCell(text: worktreeDisplay, kind: col.kind, align: col.align, tone: .muted)
                case .agentState:
                    return ProjectedTableCell(text: row.displayPillLabel, kind: col.kind, align: col.align, tone: isStale ? .muted : stateTone)
                case .pid:
                    return ProjectedTableCell(text: row.key.pid > 0 ? String(row.key.pid) : "--", kind: col.kind, align: col.align, tone: .muted)
                case .cpuPct:
                    if row.key.pid <= 0 && row.cpuPercent == 0 {
                        return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                    }
                    let macPct = row.cpuPercent / coreCount
                    let tone: TableTone = macPct >= 25 ? .critical : (macPct >= 10 ? .warning : .neutral)
                    return ProjectedTableCell(text: formatFixed(macPct, digits: 1) + "%", kind: col.kind, align: col.align, tone: tone)
                case .cores:
                    if row.key.pid <= 0 && row.cpuPercent == 0 {
                        return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                    }
                    let coresVal = row.cpuPercent / 100.0
                    return ProjectedTableCell(text: formatFixed(coresVal, digits: coresVal >= 10 ? 1 : 2) + "c", kind: col.kind, align: col.align, tone: coresVal >= 1.0 ? .warning : .neutral)
                case .mem:
                    if row.key.pid <= 0 && row.footprintBytes == 0 {
                        return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                    }
                    return ProjectedTableCell(text: formatBytes(Double(row.footprintBytes)), kind: col.kind, align: col.align, tone: .neutral)
                default:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            return ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: nil, isMuted: isStale)
        }

        let footerNote: String?
        if isStale {
            footerNote = "\(prefix)Stale agent snapshot"
        } else if fleet.feedFreshness == .permissionDenied {
            footerNote = "\(prefix)agent-events.json rejected (check 0700/0600)"
        } else {
            footerNote = nil
        }
        return ProjectedTable(columns: columns, rows: projectedRows, statusMessage: footerNote, statusTone: .warning)
    }

    private static func formatBuildElapsed(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return "--" }
        let total = Int(seconds.rounded(.down))
        if total >= 3_600 { return "\(total / 3_600)h \((total % 3_600) / 60)m" }
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    private static func projectDevBuilds(
        widget: CompiledWidget, columns: [TableColumnSpec], prefix: String, frame: TelemetryFrame
    ) -> ProjectedTable {
        guard let pulse = frame.snapshot.devPulse else {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Waiting for build telemetry...", statusTone: .muted)
        }
        if pulse.status.freshness == .permissionDenied {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Process inspection restricted", statusTone: .warning)
        }
        if pulse.status.freshness == .unavailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Build telemetry unavailable", statusTone: .warning)
        }
        if pulse.status.freshness == .baseline || pulse.buildState == .sampling {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Sampling build toolchains...", statusTone: .muted)
        }

        let isStale = pulse.status.freshness == .stale
        let items = visibleDevBuildRows(widget: widget, frame: frame)
        if items.isEmpty {
            if isStale {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Stale build snapshot", statusTone: .warning)
            }
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)CLEAR · No active local builds", statusTone: .ok)
        }

        let coreCount = Double(frame.logicalCoreCount)
        let projectedRows: [ProjectedTableRow] = items.map { row in
            let stateTone: TableTone
            let highlightTone: TableTone?
            switch row.state {
            case .hot:
                stateTone = .critical; highlightTone = isStale ? nil : .warning
            case .running:
                stateTone = .ok; highlightTone = nil
            case .idle:
                stateTone = .muted; highlightTone = nil
            }
            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .toolchain:
                    return ProjectedTableCell(text: "\(prefix)\(row.displayToolchain)", kind: col.kind, align: col.align, tone: .neutral)
                case .repo:
                    return ProjectedTableCell(text: row.repo, kind: col.kind, align: col.align, tone: .muted)
                case .buildState:
                    return ProjectedTableCell(text: row.state.pillLabel, kind: col.kind, align: col.align, tone: isStale ? .muted : stateTone)
                case .elapsed:
                    return ProjectedTableCell(text: formatBuildElapsed(row.elapsedSeconds), kind: col.kind, align: col.align, tone: .muted)
                case .cpuPct:
                    let macPct = row.cpuPercent / coreCount
                    let tone: TableTone = macPct >= 25 ? .critical : (macPct >= 10 ? .warning : .neutral)
                    return ProjectedTableCell(text: formatFixed(macPct, digits: 1) + "%", kind: col.kind, align: col.align, tone: tone)
                case .mem:
                    return ProjectedTableCell(text: formatBytes(Double(row.footprintBytes)), kind: col.kind, align: col.align, tone: .neutral)
                default:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            return ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: nil, isMuted: isStale)
        }

        let staleNote: String? = isStale ? "\(prefix)Stale build snapshot" : nil
        return ProjectedTable(columns: columns, rows: projectedRows, statusMessage: staleNote, statusTone: .warning)
    }

    private static func projectDevPorts(
        widget: CompiledWidget, columns: [TableColumnSpec], prefix: String, frame: TelemetryFrame
    ) -> ProjectedTable {
        guard let ports = frame.snapshot.devPorts else {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Waiting for local dev ports...", statusTone: .muted)
        }
        if ports.status.freshness == .unavailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Listener telemetry unavailable", statusTone: .warning)
        }

        let isStale = ports.status.freshness == .stale
        let hasFooter = isStale || ports.truncated
        let items = visibleDevPortRows(widget: widget, frame: frame)
        if items.isEmpty {
            if isStale {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Stale listener snapshot", statusTone: .warning)
            }
            if ports.truncated {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)PARTIAL SCAN · No listeners in inspected FDs", statusTone: .warning)
            }
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)CLEAR · No user TCP listeners", statusTone: .ok)
        }

        let projectedRows: [ProjectedTableRow] = items.enumerated().map { idx, row in
            let bindTone: TableTone = row.isLanExposed ? .warning : .muted
            let highlightTone: TableTone? = (!isStale && row.isLanExposed) ? .warning : nil
            let singleRowBadge: ProjectedBadge? = (widget.rows <= 1 && idx == 0 && hasFooter)
                ? ProjectedBadge(text: isStale ? "STALE" : "PARTIAL", tone: .warning)
                : nil
            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .port:
                    return ProjectedTableCell(text: "\(prefix):\(row.port)", kind: col.kind, align: col.align, tone: isStale ? .muted : .accent)
                case .name:
                    return ProjectedTableCell(text: row.processName, kind: col.kind, align: col.align, tone: .neutral)
                case .bindAddr:
                    return ProjectedTableCell(text: row.bindLabel, kind: col.kind, align: col.align, tone: isStale ? .muted : bindTone)
                case .clients:
                    return ProjectedTableCell(text: "\(row.clientCount)c", kind: col.kind, align: col.align, tone: row.clientCount > 0 ? .neutral : .muted)
                case .mem:
                    return ProjectedTableCell(text: formatBytes(Double(row.footprintBytes)), kind: col.kind, align: col.align, tone: .neutral)
                case .pid:
                    return ProjectedTableCell(text: String(row.pid), kind: col.kind, align: col.align, tone: .muted)
                default:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            return ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: singleRowBadge, isMuted: isStale)
        }

        let footerNote: String?
        if isStale && ports.truncated {
            footerNote = "\(prefix)Stale · partial scan (scan cap)"
        } else if isStale {
            footerNote = "\(prefix)Stale listener snapshot"
        } else if ports.truncated {
            footerNote = "\(prefix)Partial scan (scan cap reached)"
        } else {
            footerNote = nil
        }
        return ProjectedTable(columns: columns, rows: projectedRows, statusMessage: footerNote, statusTone: .warning)
    }

    private static func projectEgressFlows(
        widget: CompiledWidget, columns: [TableColumnSpec], prefix: String, frame: TelemetryFrame
    ) -> ProjectedTable {
        guard let atlas = frame.snapshot.egressAtlas else {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Waiting for egress flows...", statusTone: .muted)
        }
        if atlas.status.freshness == .unavailable {
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Egress telemetry unavailable", statusTone: .warning)
        }

        let isStale = atlas.status.freshness == .stale
        let hasFooter = isStale || atlas.truncated
        let items = visibleEgressFlowRows(widget: widget, frame: frame)
        if items.isEmpty {
            if isStale {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)Stale egress snapshot", statusTone: .warning)
            }
            if atlas.truncated {
                return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)PARTIAL SCAN · No public flows in inspected FDs", statusTone: .warning)
            }
            return ProjectedTable(columns: columns, rows: [], statusMessage: "\(prefix)CLEAR · No active public egress flows", statusTone: .ok)
        }

        let projectedRows: [ProjectedTableRow] = items.enumerated().map { idx, row in
            let regionTone: TableTone = row.isAnomalous ? .critical : (row.region == .other ? .warning : .accent)
            let highlightTone: TableTone? = (!isStale && row.isAnomalous) ? .critical : nil
            let singleRowBadge: ProjectedBadge? = (widget.rows <= 1 && idx == 0 && hasFooter)
                ? ProjectedBadge(text: isStale ? "STALE" : "PARTIAL", tone: .warning)
                : nil
            let portText = row.transport == .udp ? "U:\(row.remotePort)" : ":\(row.remotePort)"
            let cells = columns.map { col -> ProjectedTableCell in
                switch col.field {
                case .name:
                    return ProjectedTableCell(text: "\(prefix)\(row.processName)", kind: col.kind, align: col.align, tone: .neutral)
                case .endpoint:
                    return ProjectedTableCell(text: row.remoteAddress, kind: col.kind, align: col.align, tone: .muted)
                case .region:
                    return ProjectedTableCell(text: row.region.rawValue, kind: col.kind, align: col.align, tone: isStale ? .muted : regionTone)
                case .remotePort:
                    return ProjectedTableCell(text: portText, kind: col.kind, align: col.align, tone: row.isAnomalous ? .critical : .neutral)
                case .proto:
                    return ProjectedTableCell(text: row.transport.rawValue, kind: col.kind, align: col.align, tone: .muted)
                case .flows:
                    return ProjectedTableCell(text: "\(row.flowCount)", kind: col.kind, align: col.align, tone: row.flowCount > 1 ? .neutral : .muted)
                case .pid:
                    return ProjectedTableCell(text: String(row.pid), kind: col.kind, align: col.align, tone: .muted)
                default:
                    return ProjectedTableCell(text: "--", kind: col.kind, align: col.align, tone: .muted)
                }
            }
            return ProjectedTableRow(cells: cells, highlightTone: highlightTone, inlineBadge: singleRowBadge, isMuted: isStale)
        }

        let footerNote: String?
        if isStale && atlas.truncated {
            footerNote = "\(prefix)Stale · partial scan (scan cap)"
        } else if isStale {
            footerNote = "\(prefix)Stale egress snapshot"
        } else if atlas.truncated {
            footerNote = "\(prefix)Partial scan (scan cap reached)"
        } else {
            footerNote = nil
        }
        return ProjectedTable(columns: columns, rows: projectedRows, statusMessage: footerNote, statusTone: .warning)
    }
}
