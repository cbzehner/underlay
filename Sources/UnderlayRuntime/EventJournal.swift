import Foundation
import TelemetryCore

public enum JournalEventKind: String, Equatable, Codable, Sendable {
    case attentionEntered
    case attentionEscalated
    case attentionCleared
    case sentinelTrigger
    case samplingPaused
    case routeChanged
}

/// Compact snapshot summary attached to a journal entry for future Peek Rewind
/// without retaining full historical `TelemetrySnapshot` payloads in memory.
public struct JournalSnapshotBookmark: Equatable, Codable, Sendable {
    public var cpuPercent: Int
    public var memoryPercent: Int
    public var memoryPressure: MemoryPressureLevel
    public var thermalLevel: ThermalLevel?
    public var linkState: NetworkLinkState?
    public var topCulpritName: String?
    public var topCulpritCpuPct: Double?
    public var topCulpritPid: Int32?

    public init(
        cpuPercent: Int,
        memoryPercent: Int,
        memoryPressure: MemoryPressureLevel,
        thermalLevel: ThermalLevel? = nil,
        linkState: NetworkLinkState? = nil,
        topCulpritName: String? = nil,
        topCulpritCpuPct: Double? = nil,
        topCulpritPid: Int32? = nil
    ) {
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
        self.memoryPressure = memoryPressure
        self.thermalLevel = thermalLevel
        self.linkState = linkState
        self.topCulpritName = topCulpritName
        self.topCulpritCpuPct = topCulpritCpuPct
        self.topCulpritPid = topCulpritPid
    }

    public static func from(frame: TelemetryFrame) -> JournalSnapshotBookmark {
        let q = frame.snapshot.quantized
        let culprit: ProcessRow?
        if let runaway = frame.activeRunaways.first {
            culprit = runaway
        } else if let procs = frame.snapshot.processes,
                  !procs.isBaseline,
                  procs.status.freshness == .live || procs.status.freshness == .stale,
                  let top = procs.topCpu.first,
                  top.cpuPercent >= 1.0 {
            culprit = top
        } else {
            culprit = nil
        }
        return JournalSnapshotBookmark(
            cpuPercent: q.cpuPercent,
            memoryPercent: q.memoryPercent,
            memoryPressure: q.memoryPressure,
            thermalLevel: frame.snapshot.power?.thermalLevel,
            linkState: frame.snapshot.networkRoute?.linkState,
            topCulpritName: culprit?.name,
            topCulpritCpuPct: culprit?.cpuPercent,
            topCulpritPid: culprit?.key.pid
        )
    }
}

public struct JournalEvent: Equatable, Identifiable, Codable, Sendable {
    public var id: UInt64
    public var monotonicNs: UInt64
    public var wallUnixSeconds: Double
    public var kind: JournalEventKind
    public var level: AttentionLevel
    public var sourceKey: String
    public var summary: String
    public var detail: String?
    public var repeatCount: Int
    public var onsetObservedAfterResume: Bool
    public var bookmark: JournalSnapshotBookmark?

    public init(
        id: UInt64,
        monotonicNs: UInt64,
        wallUnixSeconds: Double,
        kind: JournalEventKind,
        level: AttentionLevel,
        sourceKey: String,
        summary: String,
        detail: String? = nil,
        repeatCount: Int = 1,
        onsetObservedAfterResume: Bool = false,
        bookmark: JournalSnapshotBookmark? = nil
    ) {
        self.id = id
        self.monotonicNs = monotonicNs
        self.wallUnixSeconds = wallUnixSeconds
        self.kind = kind
        self.level = level
        self.sourceKey = sourceKey
        self.summary = Self.capText(summary, limit: 140)
        self.detail = detail.map { Self.capText($0, limit: 240) }
        self.repeatCount = max(1, repeatCount)
        self.onsetObservedAfterResume = onsetObservedAfterResume
        self.bookmark = bookmark
    }

    public func formattedLine(timeZone: TimeZone = .current) -> String {
        let clock = Self.formatClock(wallUnixSeconds: wallUnixSeconds, timeZone: timeZone)
        let suffix = repeatCount > 1 ? " (×\(repeatCount))" : ""
        return "\(clock) · \(summary)\(suffix)"
    }

    private static func formatClock(wallUnixSeconds: Double, timeZone: TimeZone) -> String {
        guard wallUnixSeconds.isFinite, wallUnixSeconds > 0 else { return "--:--" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: wallUnixSeconds))
        let h = comps.hour ?? 0
        let m = comps.minute ?? 0
        return String(format: "%02d:%02d", h, m)
    }

    private static func capText(_ raw: String, limit: Int) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(max(1, limit - 1))) + "…"
    }
}

/// Pure, bounded, coalescing event journal folded from post-hysteresis rule evaluations
/// and OS-push sentinel triggers.
public struct EventJournal: Equatable, Sendable {
    public static let defaultCapacity = 128
    public static let defaultCoalesceWindowSeconds: Double = 60.0
    public static let minRecordedPauseSeconds: Double = 15.0

    public let capacity: Int
    public let coalesceWindowSeconds: Double
    public private(set) var events: [JournalEvent] = []
    private var nextEventID: UInt64 = 1
    private var activeSignals: [String: AttentionSignal] = [:]
    private var activeNeedsYouKeys: Set<String> = []
    private var lastRouteFingerprint: String?

    public init(
        capacity: Int = EventJournal.defaultCapacity,
        coalesceWindowSeconds: Double = EventJournal.defaultCoalesceWindowSeconds
    ) {
        self.capacity = max(1, capacity)
        self.coalesceWindowSeconds = max(0, coalesceWindowSeconds)
    }

    /// Clears displayed history while preserving active signal and route transition tracking,
    /// so ongoing steady-state conditions do not immediately re-log as newly entered.
    public mutating func clearHistory() {
        events.removeAll()
    }

    public mutating func clear() {
        events.removeAll()
        activeSignals.removeAll()
        activeNeedsYouKeys.removeAll()
        lastRouteFingerprint = nil
    }

    /// Fold one post-hysteresis sample into the journal, returning newly created or coalesced events.
    /// When `observedGroups` is supplied (for partial occluded Sentinel probes), active signals
    /// belonging to unsampled domains are preserved instead of being falsely marked resolved.
    @discardableResult
    public mutating func fold(
        frame: TelemetryFrame,
        evaluated: EvaluatedRules,
        isPostPauseResume: Bool = false,
        pauseGapSeconds: Double? = nil,
        pauseReason: PauseReason? = nil,
        sentinelSource: String? = nil,
        observedGroups: MetricGroup? = nil
    ) -> [JournalEvent] {
        let mono = frame.snapshot.monotonicNs
        let wall = frame.snapshot.wallUnixSeconds ?? 0
        let bookmark = JournalSnapshotBookmark.from(frame: frame)
        var emitted: [JournalEvent] = []

        // 1. Honest sampling gap marker on resume.
        if isPostPauseResume,
           let gap = pauseGapSeconds,
           gap.isFinite,
           gap >= Self.minRecordedPauseSeconds {
            let reasonLabel = pauseReason.map { " (\($0.label))" } ?? ""
            let summary = "Sampling paused for \(formatShortDuration(gap))\(reasonLabel)"
            let detail = "No continuous desktop polling ran during this interval."
            let ev = appendOrCoalesce(
                monotonicNs: mono,
                wallUnixSeconds: wall,
                kind: .samplingPaused,
                level: .nominal,
                sourceKey: "sys:pause:\(pauseReason?.rawValue ?? "paused")",
                summary: summary,
                detail: detail,
                onsetObservedAfterResume: false,
                bookmark: bookmark
            )
            emitted.append(ev)
        }

        // 2. Attention spine transitions (post-hysteresis).
        let assessment = AttentionAssessment.assess(
            frame: frame,
            evaluated: evaluated,
            isPostPauseResume: isPostPauseResume
        )
        var currentByKey = Dictionary(
            assessment.signals.map { ($0.sourceKey, $0) },
            uniquingKeysWith: { lhs, rhs in lhs.level >= rhs.level ? lhs : rhs }
        )
        // Preserve active signals for domains not sampled during a partial occluded Sentinel probe.
        if let observedGroups {
            for (key, prev) in activeSignals where currentByKey[key] == nil {
                if let group = prev.metricGroup, !observedGroups.isSuperset(of: group) {
                    currentByKey[key] = prev
                }
            }
        }

        for signal in assessment.signals {
            if signal.level == .needsYou {
                activeNeedsYouKeys.insert(signal.sourceKey)
            }
            if let prev = activeSignals[signal.sourceKey] {
                if signal.level > prev.level {
                    let ev = appendOrCoalesce(
                        monotonicNs: mono,
                        wallUnixSeconds: wall,
                        kind: sentinelSource != nil ? .sentinelTrigger : .attentionEscalated,
                        level: signal.level,
                        sourceKey: signal.sourceKey,
                        summary: signal.title,
                        detail: enrichDetail(signal.detail, sentinelSource: sentinelSource, observedAfterResume: signal.onsetObservedAfterResume),
                        onsetObservedAfterResume: signal.onsetObservedAfterResume,
                        bookmark: bookmark
                    )
                    emitted.append(ev)
                }
            } else {
                let kind: JournalEventKind = (sentinelSource != nil) ? .sentinelTrigger : .attentionEntered
                let ev = appendOrCoalesce(
                    monotonicNs: mono,
                    wallUnixSeconds: wall,
                    kind: kind,
                    level: signal.level,
                    sourceKey: signal.sourceKey,
                    summary: signal.title,
                    detail: enrichDetail(signal.detail, sentinelSource: sentinelSource, observedAfterResume: signal.onsetObservedAfterResume),
                    onsetObservedAfterResume: signal.onsetObservedAfterResume,
                    bookmark: bookmark
                )
                emitted.append(ev)
            }
        }

        // Record clears for signals that reached `needsYou` (including those that stepped down via `notice` before clearing).
        for (key, prev) in activeSignals.sorted(by: { $0.key < $1.key }) where currentByKey[key] == nil {
            let wasNeedsYou = activeNeedsYouKeys.remove(key) != nil || prev.level == .needsYou
            if wasNeedsYou {
                let baseSubject = prev.title.split(separator: "·", maxSplits: 1).first.map {
                    String($0).trimmingCharacters(in: .whitespaces)
                } ?? prev.title
                let ev = appendOrCoalesce(
                    monotonicNs: mono,
                    wallUnixSeconds: wall,
                    kind: .attentionCleared,
                    level: .nominal,
                    sourceKey: key,
                    summary: "Resolved · \(baseSubject)",
                    detail: "Condition returned to nominal.",
                    onsetObservedAfterResume: false,
                    bookmark: bookmark
                )
                emitted.append(ev)
            }
        }
        activeSignals = currentByKey

        // 3. Route / VPN transition tracking (only when live route data is present).
        if let route = frame.snapshot.networkRoute, route.status.freshness != .unavailable {
            let fp = "\(route.linkState.rawValue)|\(route.interfaceName)|\(route.tunnelMode.rawValue)|\(route.vpnInterface ?? "")"
            if let prevFp = lastRouteFingerprint, prevFp != fp {
                let vpnText = route.vpnInterface.map { " via \($0)" } ?? ""
                let summary: String
                let level: AttentionLevel
                if route.linkState == .offline {
                    summary = "Route offline"
                    level = .needsYou
                } else {
                    summary = "Route \(route.interfaceName) · \(route.tunnelMode.label)\(vpnText)"
                    level = route.linkState == .degraded ? .notice : .nominal
                }
                // Include the destination route fingerprint in sourceKey so opposite transitions
                // (e.g. VPN connect then disconnect) remain distinct timeline entries.
                let ev = appendOrCoalesce(
                    monotonicNs: mono,
                    wallUnixSeconds: wall,
                    kind: sentinelSource == "route" ? .sentinelTrigger : .routeChanged,
                    level: level,
                    sourceKey: "sys:route:\(fp)",
                    summary: summary,
                    detail: enrichDetail("Default interface \(route.interfaceName) (\(route.hardwareKind))", sentinelSource: sentinelSource, observedAfterResume: isPostPauseResume),
                    onsetObservedAfterResume: isPostPauseResume,
                    bookmark: bookmark
                )
                emitted.append(ev)
            }
            lastRouteFingerprint = fp
        }

        return emitted
    }

    public func folding(
        frame: TelemetryFrame,
        evaluated: EvaluatedRules,
        isPostPauseResume: Bool = false,
        pauseGapSeconds: Double? = nil,
        pauseReason: PauseReason? = nil,
        sentinelSource: String? = nil,
        observedGroups: MetricGroup? = nil
    ) -> EventJournal {
        var copy = self
        _ = copy.fold(
            frame: frame,
            evaluated: evaluated,
            isPostPauseResume: isPostPauseResume,
            pauseGapSeconds: pauseGapSeconds,
            pauseReason: pauseReason,
            sentinelSource: sentinelSource,
            observedGroups: observedGroups
        )
        return copy
    }

    /// Returns currently tracked active signals (useful when merging partial occluded Sentinel probes).
    public var currentActiveSignals: [AttentionSignal] {
        activeSignals.values.sorted { lhs, rhs in
            if lhs.level != rhs.level { return lhs.level > rhs.level }
            return lhs.sourceKey < rhs.sourceKey
        }
    }

    private func enrichDetail(_ base: String, sentinelSource: String?, observedAfterResume: Bool) -> String {
        var parts = [base]
        if let sentinelSource, !sentinelSource.isEmpty {
            parts.append("captured by occluded \(sentinelSource) sentinel")
        }
        if observedAfterResume && !base.localizedCaseInsensitiveContains("resume") {
            parts.append("first observed on resume")
        }
        return parts.joined(separator: " · ")
    }

    private mutating func appendOrCoalesce(
        monotonicNs: UInt64,
        wallUnixSeconds: Double,
        kind: JournalEventKind,
        level: AttentionLevel,
        sourceKey: String,
        summary: String,
        detail: String?,
        onsetObservedAfterResume: Bool,
        bookmark: JournalSnapshotBookmark?
    ) -> JournalEvent {
        // Coalesce repeated identical events within the trailing window (last 6 entries & coalesceWindowSeconds).
        let searchStart = max(0, events.count - 6)
        for idx in stride(from: events.count - 1, through: searchStart, by: -1) {
            let existing = events[idx]
            guard existing.sourceKey == sourceKey && existing.kind == kind && existing.level == level else { continue }
            let withinWindow: Bool
            if monotonicNs > 0 && existing.monotonicNs > 0 && monotonicNs >= existing.monotonicNs {
                withinWindow = Double(monotonicNs - existing.monotonicNs) / 1e9 <= coalesceWindowSeconds
            } else if wallUnixSeconds > 0 && existing.wallUnixSeconds > 0 && wallUnixSeconds >= existing.wallUnixSeconds {
                withinWindow = (wallUnixSeconds - existing.wallUnixSeconds) <= coalesceWindowSeconds
            } else {
                withinWindow = false
            }
            if withinWindow {
                var updated = existing
                updated.monotonicNs = monotonicNs
                updated.wallUnixSeconds = wallUnixSeconds
                updated.summary = summary
                updated.detail = detail
                updated.repeatCount += 1
                updated.bookmark = bookmark
                // Move coalesced event to the tail so newest-first views stay chronologically ordered.
                events.remove(at: idx)
                events.append(updated)
                return updated
            }
        }

        let event = JournalEvent(
            id: nextEventID,
            monotonicNs: monotonicNs,
            wallUnixSeconds: wallUnixSeconds,
            kind: kind,
            level: level,
            sourceKey: sourceKey,
            summary: summary,
            detail: detail,
            repeatCount: 1,
            onsetObservedAfterResume: onsetObservedAfterResume,
            bookmark: bookmark
        )
        nextEventID &+= 1
        events.append(event)
        if events.count > capacity {
            events.removeFirst(events.count - capacity)
        }
        return event
    }
}
