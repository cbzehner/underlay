import Foundation
import TelemetryCore

/// Unified calm-attention severity shared across desktop quiet emphasis,
/// event journal transitions, silent menu-bar dot, and HUD Peek.
public enum AttentionLevel: Int, Comparable, CaseIterable, Codable, Sendable {
    case nominal = 0
    case notice = 1
    case needsYou = 2

    public static func < (lhs: AttentionLevel, rhs: AttentionLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .notice: return "Notice"
        case .needsYou: return "Needs You"
        }
    }

    public var shortKey: String {
        switch self {
        case .nominal: return "nominal"
        case .notice: return "notice"
        case .needsYou: return "needs-you"
        }
    }
}

/// Structured "Why is this highlighted?" provenance attached to every active rule.
public struct RuleProvenance: Equatable, Hashable, Codable, Sendable {
    public var panelID: String?
    public var metric: MetricID
    public var op: RuleOp
    public var thresholdSummary: String
    public var triggerValueSummary: String
    public var attentionLevel: AttentionLevel
    public var onsetMonotonicNs: UInt64
    public var onsetWallUnixSeconds: Double?
    public var onsetObservedAfterResume: Bool
    public var consecutiveSamples: Int
    public var holdRemaining: Int

    public init(
        panelID: String?,
        metric: MetricID,
        op: RuleOp,
        thresholdSummary: String,
        triggerValueSummary: String,
        attentionLevel: AttentionLevel,
        onsetMonotonicNs: UInt64,
        onsetWallUnixSeconds: Double?,
        onsetObservedAfterResume: Bool,
        consecutiveSamples: Int,
        holdRemaining: Int
    ) {
        self.panelID = panelID
        self.metric = metric
        self.op = op
        self.thresholdSummary = thresholdSummary
        self.triggerValueSummary = triggerValueSummary
        self.attentionLevel = attentionLevel
        self.onsetMonotonicNs = onsetMonotonicNs
        self.onsetWallUnixSeconds = onsetWallUnixSeconds
        self.onsetObservedAfterResume = onsetObservedAfterResume
        self.consecutiveSamples = consecutiveSamples
        self.holdRemaining = holdRemaining
    }

    public var sourceKey: String {
        "rule:\(panelID ?? "global"):\(metric.rawValue)"
    }

    public func ageSeconds(nowMonotonicNs: UInt64?, nowWallUnixSeconds: Double?) -> Double? {
        if let nowMono = nowMonotonicNs, onsetMonotonicNs > 0, nowMono >= onsetMonotonicNs {
            return Double(nowMono - onsetMonotonicNs) / 1e9
        }
        if let nowWall = nowWallUnixSeconds, let onsetWall = onsetWallUnixSeconds, nowWall >= onsetWall {
            return nowWall - onsetWall
        }
        return nil
    }

    public func explanation(nowMonotonicNs: UInt64? = nil, nowWallUnixSeconds: Double? = nil) -> String {
        let metricName = Self.humanMetricName(metric)
        let condition: String
        if op == .eq, metric.kind == .state {
            condition = "\(metricName) \(triggerValueSummary.lowercased())"
        } else {
            condition = "\(metricName) \(thresholdSummary) (now \(triggerValueSummary))"
        }
        var timingParts: [String] = []
        if onsetObservedAfterResume {
            timingParts.append("first observed on resume")
        } else if let age = ageSeconds(nowMonotonicNs: nowMonotonicNs, nowWallUnixSeconds: nowWallUnixSeconds) {
            if age >= 1.0 {
                timingParts.append("\(formatShortDuration(age)) ago")
            } else {
                timingParts.append("just now")
            }
        }
        if consecutiveSamples > 1 {
            timingParts.append("held \(consecutiveSamples) samples")
        } else if holdRemaining > 0 {
            timingParts.append("holding \(holdRemaining)")
        }
        if timingParts.isEmpty {
            return condition
        }
        return "\(condition) · \(timingParts.joined(separator: ", "))"
    }

    public static func humanMetricName(_ metric: MetricID) -> String {
        switch metric {
        case .cpuTotal: return "CPU"
        case .memoryPressure: return "Memory pressure"
        case .memoryUsedFraction: return "Memory"
        case .powerThermalState: return "Thermal state"
        case .procSentinelState: return "Process sentinel"
        case .diskHeadroomState: return "Disk headroom"
        case .aiQuotaState: return "AI quota"
        case .netLinkState: return "Network link"
        case .procAgentState: return "Coding agents"
        case .devBuildState: return "Build pulse"
        case .netListenerState: return "Dev ports"
        case .netEgressState: return "Egress atlas"
        default: return metric.rawValue
        }
    }
}

/// A normalized attention signal emitted by either an evaluated pack rule or a system-wide check.
public struct AttentionSignal: Equatable, Hashable, Codable, Sendable {
    public var sourceKey: String
    public var panelID: String?
    public var level: AttentionLevel
    public var title: String
    public var detail: String
    public var onsetObservedAfterResume: Bool
    public var metricGroupRaw: Int?

    public var metricGroup: MetricGroup? {
        metricGroupRaw.map { MetricGroup(rawValue: $0) }
    }

    public init(
        sourceKey: String,
        panelID: String?,
        level: AttentionLevel,
        title: String,
        detail: String,
        onsetObservedAfterResume: Bool = false,
        metricGroup: MetricGroup? = nil
    ) {
        self.sourceKey = sourceKey
        self.panelID = panelID
        self.level = level
        self.title = title
        self.detail = detail
        self.onsetObservedAfterResume = onsetObservedAfterResume
        self.metricGroupRaw = metricGroup?.rawValue
    }
}

/// Complete calm-attention assessment for a frame and its evaluated pack rules.
public struct AttentionAssessment: Equatable, Sendable {
    public var level: AttentionLevel
    public var signals: [AttentionSignal]
    public var panelLevels: [String: AttentionLevel]
    public var provenance: [RuleProvenance]

    public init(
        level: AttentionLevel = .nominal,
        signals: [AttentionSignal] = [],
        panelLevels: [String: AttentionLevel] = [:],
        provenance: [RuleProvenance] = []
    ) {
        self.level = level
        self.signals = signals
        self.panelLevels = panelLevels
        self.provenance = provenance
    }

    public static func assess(
        frame: TelemetryFrame,
        evaluated: EvaluatedRules = EvaluatedRules(),
        isPostPauseResume: Bool = false
    ) -> AttentionAssessment {
        var signalsByKey: [String: AttentionSignal] = [:]
        var panelLevels = evaluated.panelAttention
        var maxLevel = evaluated.maxAttention

        func upsert(_ candidate: AttentionSignal) {
            if let existing = signalsByKey[candidate.sourceKey] {
                if candidate.level > existing.level {
                    signalsByKey[candidate.sourceKey] = candidate
                } else if candidate.level == existing.level, candidate.title < existing.title {
                    signalsByKey[candidate.sourceKey] = candidate
                }
            } else {
                signalsByKey[candidate.sourceKey] = candidate
            }
            if candidate.level > maxLevel { maxLevel = candidate.level }
        }

        let nowMono = frame.snapshot.monotonicNs
        let nowWall = frame.snapshot.wallUnixSeconds

        // 1. Pack rule provenance (already post-hysteresis). Merge duplicate keys cleanly
        // across multi-display packs or overlapping rules on the same (scope, metric).
        for prov in evaluated.provenance {
            let key = prov.sourceKey
            if let pid = prov.panelID {
                panelLevels[pid] = max(panelLevels[pid] ?? .nominal, prov.attentionLevel)
            }
            let culpritSuffix = causalCulpritSuffix(for: prov.metric, frame: frame)
            let baseTitle = shortRuleTitle(prov: prov)
            let title = culpritSuffix.map { "\(baseTitle) · \($0)" } ?? baseTitle
            let detail = prov.explanation(nowMonotonicNs: nowMono, nowWallUnixSeconds: nowWall)
            upsert(AttentionSignal(
                sourceKey: key,
                panelID: prov.panelID,
                level: prov.attentionLevel,
                title: title,
                detail: detail,
                onsetObservedAfterResume: prov.onsetObservedAfterResume,
                metricGroup: prov.metric.group
            ))
        }

        // 2. Pack-independent system checks so occluded Sentinel ticks and compact packs
        // still drive the silent menu-bar attention dot and event journal accurately.
        let ruleCoveredMetrics = Set(evaluated.provenance.map(\.metric))

        if !ruleCoveredMetrics.contains(.procSentinelState) {
            let runaways = frame.activeRunaways
            if let top = runaways.first(where: { $0.flag == .orphanCpu || $0.flag == .highCpu }) {
                let title = "Runaway · \(top.name) \(Int(top.cpuPercent.rounded()))%"
                let detail = "\(formatRunawayTag(top)) (PID \(top.key.pid), \(formatBytes(Double(top.footprintBytes))))"
                upsert(AttentionSignal(
                    sourceKey: "sys:runaway",
                    panelID: nil,
                    level: .needsYou,
                    title: title,
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .processes
                ))
            } else if let wake = runaways.first(where: { $0.flag == .wakeups }) {
                let title = "Wakeup storm · \(wake.name) \(Int(wake.pkgWakeupsPerSec.rounded()))/s"
                let detail = "PID \(wake.key.pid) · \(Int(wake.pkgWakeupsPerSec.rounded())) idle wakeups/s"
                upsert(AttentionSignal(
                    sourceKey: "sys:wakeups",
                    panelID: nil,
                    level: .notice,
                    title: title,
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .processes
                ))
            }
        }

        if !ruleCoveredMetrics.contains(.memoryPressure) {
            switch frame.snapshot.memory.pressure {
            case .critical:
                let culprit = topMemoryCulprit(frame: frame)
                let title = culprit.map { "Memory pressure critical · \($0)" } ?? "Memory pressure critical"
                let detail = "RAM \(frame.snapshot.quantized.memoryPercent)% · swap \(formatBytes(Double(frame.snapshot.memory.swapUsedBytes)))"
                upsert(AttentionSignal(
                    sourceKey: "sys:memory",
                    panelID: nil,
                    level: .needsYou,
                    title: title,
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .coreFast
                ))
            case .warning:
                let culprit = topMemoryCulprit(frame: frame)
                let title = culprit.map { "Memory pressure warning · \($0)" } ?? "Memory pressure warning"
                let detail = "RAM \(frame.snapshot.quantized.memoryPercent)% · swap \(formatBytes(Double(frame.snapshot.memory.swapUsedBytes)))"
                upsert(AttentionSignal(
                    sourceKey: "sys:memory",
                    panelID: nil,
                    level: .notice,
                    title: title,
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .coreFast
                ))
            case .normal, .unknown:
                break
            }
        }

        if !ruleCoveredMetrics.contains(.powerThermalState),
           let power = frame.snapshot.power,
           power.status.freshness != .unavailable {
            switch power.thermalLevel {
            case .critical, .serious:
                let culprit = topCpuCulprit(frame: frame)
                let stateWord = power.thermalLevel.label.lowercased()
                let title = culprit.map { "Thermal \(stateWord) · \($0)" } ?? "Thermal \(stateWord)"
                let detail = power.systemWatts.map { "System load \(formatWatts($0))" } ?? "macOS thermal pressure is \(stateWord)"
                upsert(AttentionSignal(
                    sourceKey: "sys:thermal",
                    panelID: nil,
                    level: .needsYou,
                    title: title,
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .power
                ))
            case .fair, .nominal:
                break
            }
        }

        if !ruleCoveredMetrics.contains(.diskHeadroomState),
           let storage = frame.snapshot.storage,
           storage.status.freshness != .unavailable,
           storage.spaceAvailable,
           let headroom = storage.headroom {
            if headroom == .critical {
                upsert(AttentionSignal(
                    sourceKey: "sys:disk",
                    panelID: nil,
                    level: .needsYou,
                    title: "Disk headroom critical · \(formatBytes(Double(storage.freeBytes))) free",
                    detail: "\(storage.volumeName) has \(formatBytes(Double(storage.freeBytes))) strictly free",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .storage
                ))
            } else if headroom == .low {
                upsert(AttentionSignal(
                    sourceKey: "sys:disk",
                    panelID: nil,
                    level: .notice,
                    title: "Disk headroom low · \(formatBytes(Double(storage.freeBytes))) free",
                    detail: "\(storage.volumeName) has \(formatBytes(Double(storage.freeBytes))) strictly free",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .storage
                ))
            }
        }

        if !ruleCoveredMetrics.contains(.aiQuotaState),
           let ai = frame.snapshot.aiQuotas,
           ai.status.freshness == .live || ai.status.freshness == .stale {
            if ai.burnState == .critical {
                let top = ai.topProviderName ?? "AI provider"
                upsert(AttentionSignal(
                    sourceKey: "sys:ai-quota",
                    panelID: nil,
                    level: .needsYou,
                    title: "AI quota critical · \(top)",
                    detail: "AI quota burn state is critical",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .aiQuotas
                ))
            } else if ai.burnState == .hot {
                let top = ai.topProviderName ?? "AI provider"
                upsert(AttentionSignal(
                    sourceKey: "sys:ai-quota",
                    panelID: nil,
                    level: .notice,
                    title: "AI quota hot · \(top)",
                    detail: "AI quota burn state is hot",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .aiQuotas
                ))
            }
        }

        if !ruleCoveredMetrics.contains(.netLinkState),
           let route = frame.snapshot.networkRoute,
           route.status.freshness != .unavailable {
            if route.linkState == .offline {
                upsert(AttentionSignal(
                    sourceKey: "sys:network",
                    panelID: nil,
                    level: .needsYou,
                    title: "Network offline",
                    detail: "No active default network route",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .networkRoute
                ))
            } else if route.linkState == .degraded {
                upsert(AttentionSignal(
                    sourceKey: "sys:network",
                    panelID: nil,
                    level: .notice,
                    title: "Network link degraded · \(route.interfaceName)",
                    detail: "Elevated packet loss or interface errors on \(route.interfaceName)",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .networkRoute
                ))
            }
        }

        if !ruleCoveredMetrics.contains(.procAgentState),
           let agents = frame.snapshot.codingAgents,
           agents.status.freshness == .live || agents.status.freshness == .stale {
            if agents.fleetState == .approval,
               let row = agents.agents.first(where: { $0.state == .approval }) {
                let toolSuffix = row.hookToolName.map { " · \($0)" } ?? ""
                let detail = row.hookSummary ?? "Agent waiting for tool approval (hook-verified)"
                upsert(AttentionSignal(
                    sourceKey: "sys:agents",
                    panelID: nil,
                    level: .needsYou,
                    title: "Agent needs approval · \(row.agent.displayName) (\(row.worktree))\(toolSuffix)",
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .codingAgents
                ))
            } else if agents.fleetState == .error,
                      let row = agents.agents.first(where: { $0.state == .error }) {
                let detail = row.hookSummary ?? "Agent reported an error (hook-verified)"
                upsert(AttentionSignal(
                    sourceKey: "sys:agents",
                    panelID: nil,
                    level: .needsYou,
                    title: "Coding agent error · \(row.agent.displayName) (\(row.worktree))",
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .codingAgents
                ))
            } else if agents.fleetState == .stalled {
                let stalled = agents.agents.first { $0.state == .stalled }
                let who = stalled.map { "\($0.agent.displayName) (\($0.worktree))" } ?? "\(agents.stalledCount) agent(s)"
                upsert(AttentionSignal(
                    sourceKey: "sys:agents",
                    panelID: nil,
                    level: .needsYou,
                    title: "Coding agent stalled · \(who)",
                    detail: "Detected sustained high CPU without progress",
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .codingAgents
                ))
            } else if let waitingInput = agents.agents.first(where: { $0.state == .input && $0.source == .hook }) {
                let detail = waitingInput.hookSummary ?? "Agent waiting for user input (hook-verified)"
                upsert(AttentionSignal(
                    sourceKey: "sys:agents",
                    panelID: nil,
                    level: .notice,
                    title: "Agent waiting for input · \(waitingInput.agent.displayName) (\(waitingInput.worktree))",
                    detail: detail,
                    onsetObservedAfterResume: isPostPauseResume,
                    metricGroup: .codingAgents
                ))
            }
        }

        if !ruleCoveredMetrics.contains(.netEgressState),
           let egress = frame.snapshot.egressAtlas,
           egress.status.freshness == .live || egress.status.freshness == .stale,
           egress.state == .anomaly {
            let flow = egress.flows.first(where: \.isAnomalous)
            let who = flow.map { "\($0.processName) → \($0.remoteAddress):\($0.remotePort)" } ?? "\(egress.anomalyCount) flow(s)"
            upsert(AttentionSignal(
                sourceKey: "sys:egress",
                panelID: nil,
                level: .needsYou,
                title: "Egress anomaly · \(who)",
                detail: "\(egress.anomalyCount) non-standard outbound flow(s)",
                onsetObservedAfterResume: isPostPauseResume,
                metricGroup: .egressAtlas
            ))
        }

        // Order highest severity first, then deterministically by sourceKey.
        let signals = signalsByKey.values.sorted { lhs, rhs in
            if lhs.level != rhs.level { return lhs.level > rhs.level }
            return lhs.sourceKey < rhs.sourceKey
        }

        return AttentionAssessment(
            level: maxLevel,
            signals: signals,
            panelLevels: panelLevels,
            provenance: evaluated.provenance
        )
    }

    public static func topCpuCulprit(frame: TelemetryFrame) -> String? {
        guard let procs = frame.snapshot.processes,
              procs.status.freshness == .live || procs.status.freshness == .stale,
              !procs.isBaseline else { return nil }
        if let runaway = frame.activeRunaways.first(where: { $0.flag == .orphanCpu || $0.flag == .highCpu }) {
            return "\(runaway.name) \(Int(runaway.cpuPercent.rounded()))%"
        }
        if let top = procs.topCpu.first, top.cpuPercent >= 40 {
            return "\(top.name) \(Int(top.cpuPercent.rounded()))%"
        }
        return nil
    }

    public static func topMemoryCulprit(frame: TelemetryFrame) -> String? {
        // `ri_phys_footprint` (`topMem`) needs no delta window and is valid even on `.baseline` samples.
        guard let procs = frame.snapshot.processes,
              procs.status.freshness == .live || procs.status.freshness == .stale || procs.status.freshness == .baseline,
              let top = procs.topMem.first,
              top.footprintBytes >= 512 * 1_048_576 else { return nil }
        return "\(top.name) \(formatBytes(Double(top.footprintBytes)))"
    }

    public static func causalCulpritSuffix(for metric: MetricID, frame: TelemetryFrame) -> String? {
        switch metric {
        case .cpuTotal, .powerThermalState, .procSentinelState:
            return topCpuCulprit(frame: frame)
        case .memoryPressure, .memoryUsedFraction:
            return topMemoryCulprit(frame: frame)
        case .aiQuotaState:
            if let top = frame.snapshot.aiQuotas?.topProviderName, !top.isEmpty { return top }
            return nil
        case .procAgentState:
            if let approval = frame.snapshot.codingAgents?.agents.first(where: { $0.state == .approval }) {
                let tool = approval.hookToolName.map { " · \($0)" } ?? ""
                return "\(approval.agent.displayName) (\(approval.worktree))\(tool)"
            }
            if let errored = frame.snapshot.codingAgents?.agents.first(where: { $0.state == .error }) {
                return "\(errored.agent.displayName) (\(errored.worktree))"
            }
            if let stalled = frame.snapshot.codingAgents?.agents.first(where: { $0.state == .stalled }) {
                return "\(stalled.agent.displayName) (\(stalled.worktree))"
            }
            return nil
        case .netEgressState:
            if let flow = frame.snapshot.egressAtlas?.flows.first(where: \.isAnomalous) {
                return "\(flow.processName):\(flow.remotePort)"
            }
            return nil
        case .diskHeadroomState:
            if let st = frame.snapshot.storage, st.spaceAvailable {
                return "\(formatBytes(Double(st.freeBytes))) free"
            }
            return nil
        default:
            return nil
        }
    }

    private static func shortRuleTitle(prov: RuleProvenance) -> String {
        let name = RuleProvenance.humanMetricName(prov.metric)
        if prov.op == .eq, prov.metric.kind == .state {
            return "\(name) \(prov.triggerValueSummary.lowercased())"
        }
        return "\(name) \(prov.triggerValueSummary)"
    }
}
