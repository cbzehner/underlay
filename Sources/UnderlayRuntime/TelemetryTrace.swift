import Foundation
import TelemetryCore

public struct TelemetryTraceError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct TelemetryTraceRecord: Equatable, Codable, Sendable {
    public var schemaVersion: Int
    public var snapshot: TelemetrySnapshot

    public init(schemaVersion: Int = TelemetryTraceCodec.currentSchemaVersion, snapshot: TelemetrySnapshot) {
        self.schemaVersion = schemaVersion
        self.snapshot = snapshot
    }
}

public enum TelemetryTraceCodec {
    public static let currentSchemaVersion = 1
    public static let maxRecordCount = 100_000
    public static let maxLineBytes = 2 * 1024 * 1024

    public static func encodeLine(_ snapshot: TelemetrySnapshot) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(TelemetryTraceRecord(schemaVersion: currentSchemaVersion, snapshot: snapshot))
        guard let line = String(data: data, encoding: .utf8) else {
            throw TelemetryTraceError("Unable to encode trace record as UTF-8")
        }
        return line
    }

    public static func decodeLine(_ line: String, lineNumber: Int = 1) throws -> TelemetryTraceRecord {
        let bytes = Data(line.utf8)
        guard bytes.count <= maxLineBytes else {
            throw TelemetryTraceError("Trace line \(lineNumber) exceeds maximum size (\(maxLineBytes) bytes)")
        }
        let record: TelemetryTraceRecord
        do {
            record = try JSONDecoder().decode(TelemetryTraceRecord.self, from: bytes)
        } catch {
            throw TelemetryTraceError("Invalid trace JSON on line \(lineNumber): \(error.localizedDescription)")
        }
        guard record.schemaVersion == currentSchemaVersion else {
            throw TelemetryTraceError("Unsupported trace schemaVersion \(record.schemaVersion) on line \(lineNumber) (expected \(currentSchemaVersion))")
        }
        return record
    }

    public static func encodeNDJSON(_ snapshots: [TelemetrySnapshot]) throws -> Data {
        guard !snapshots.isEmpty else {
            throw TelemetryTraceError("Cannot encode an empty trace")
        }
        guard snapshots.count <= maxRecordCount else {
            throw TelemetryTraceError("Trace exceeds maximum record count (\(maxRecordCount))")
        }
        var lines: [String] = []
        lines.reserveCapacity(snapshots.count)
        for snap in snapshots {
            lines.append(try encodeLine(snap))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    public static func decodeNDJSON(_ data: Data) throws -> [TelemetrySnapshot] {
        var snapshots: [TelemetrySnapshot] = []
        var lineNumber = 0
        // Split on raw LF bytes (0x0A) so CRLF sequences are handled cleanly on Swift Character boundaries.
        for rawSlice in data.split(separator: 0x0A, omittingEmptySubsequences: false) {
            lineNumber += 1
            let cleanSlice = rawSlice.last == 0x0D ? rawSlice.dropLast() : rawSlice
            guard let line = String(data: Data(cleanSlice), encoding: .utf8) else {
                throw TelemetryTraceError("Trace line \(lineNumber) is not valid UTF-8")
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard snapshots.count < maxRecordCount else {
                throw TelemetryTraceError("Trace exceeds maximum record count (\(maxRecordCount))")
            }
            let record = try decodeLine(trimmed, lineNumber: lineNumber)
            snapshots.append(record.snapshot)
        }
        guard !snapshots.isEmpty else {
            throw TelemetryTraceError("Trace contains no snapshot records")
        }
        return snapshots
    }

    public static func loadNDJSON(from url: URL) throws -> [TelemetrySnapshot] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw TelemetryTraceError("Cannot read trace '\(url.path)': \(error.localizedDescription)")
        }
        return try decodeNDJSON(data)
    }
}

public struct TelemetryTraceRuleTransition: Equatable, Sendable {
    public var frameIndex: Int
    public var monotonicNs: UInt64
    public var panelID: String
    public var chrome: ChromeStyle
    public var entered: Bool

    public init(frameIndex: Int, monotonicNs: UInt64, panelID: String, chrome: ChromeStyle, entered: Bool) {
        self.frameIndex = frameIndex
        self.monotonicNs = monotonicNs
        self.panelID = panelID
        self.chrome = chrome
        self.entered = entered
    }
}

public struct TelemetryTraceEvalResult: Equatable, Sendable {
    public var frameCount: Int
    public var ruleActivations: [String: Int]
    public var ruleTransitions: [TelemetryTraceRuleTransition]
    public var collapseTransitions: Int
    public var projectedTableRows: Int
    public var renderedTexts: Int
    public var avgEvalUs: Double
    public var p95EvalUs: Double
    public var frameTimesUs: [Double]
    public var journalEvents: [JournalEvent]
    public var finalAttention: AttentionLevel
    public var finalProvenance: [RuleProvenance]
    public var finalHitMap: PeekHitMap

    public init(
        frameCount: Int,
        ruleActivations: [String: Int],
        ruleTransitions: [TelemetryTraceRuleTransition],
        collapseTransitions: Int,
        projectedTableRows: Int,
        renderedTexts: Int,
        avgEvalUs: Double,
        p95EvalUs: Double,
        frameTimesUs: [Double] = [],
        journalEvents: [JournalEvent] = [],
        finalAttention: AttentionLevel = .nominal,
        finalProvenance: [RuleProvenance] = [],
        finalHitMap: PeekHitMap = PeekHitMap()
    ) {
        self.frameCount = frameCount
        self.ruleActivations = ruleActivations
        self.ruleTransitions = ruleTransitions
        self.collapseTransitions = collapseTransitions
        self.projectedTableRows = projectedTableRows
        self.renderedTexts = renderedTexts
        self.avgEvalUs = avgEvalUs
        self.p95EvalUs = p95EvalUs
        self.frameTimesUs = frameTimesUs
        self.journalEvents = journalEvents
        self.finalAttention = finalAttention
        self.finalProvenance = finalProvenance
        self.finalHitMap = finalHitMap
    }
}

public func nearestRankPercentile(_ sorted: [Double], fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let idx = max(0, min(sorted.count - 1, Int(ceil(Double(sorted.count) * fraction)) - 1))
    return sorted[idx]
}

public struct TelemetryTraceReplayer {
    public private(set) var cpuHistory: RingBuffer<Double>
    public private(set) var memoryHistory: RingBuffer<Double>
    public private(set) var netRxHistory: RingBuffer<Double>
    public private(set) var netTxHistory: RingBuffer<Double>
    public private(set) var powerWattsHistory: RingBuffer<Double>
    public private(set) var powerSystemWattsHistory: RingBuffer<Double>
    public private(set) var diskReadHistory: RingBuffer<Double>
    public private(set) var diskWriteHistory: RingBuffer<Double>
    public private(set) var netRttHistory: RingBuffer<Double>

    private var lastPowerUpdatedNs: UInt64?
    private var lastStorageUpdatedNs: UInt64?
    private var lastRttGeneratedAt: Double?
    private var lastRttFallbackValue: Double?

    public init(historyCapacity: Int = 256) {
        cpuHistory = RingBuffer(capacity: historyCapacity)
        memoryHistory = RingBuffer(capacity: historyCapacity)
        netRxHistory = RingBuffer(capacity: historyCapacity)
        netTxHistory = RingBuffer(capacity: historyCapacity)
        powerWattsHistory = RingBuffer(capacity: historyCapacity)
        powerSystemWattsHistory = RingBuffer(capacity: historyCapacity)
        diskReadHistory = RingBuffer(capacity: historyCapacity)
        diskWriteHistory = RingBuffer(capacity: historyCapacity)
        netRttHistory = RingBuffer(capacity: historyCapacity)
    }

    public mutating func ingest(
        _ snapshot: TelemetrySnapshot,
        aiQuotasDisplay: AIQuotasDisplayMode = .used,
        ignoredProcessKeys: Set<ProcessKey> = [],
        packError: String? = nil
    ) -> TelemetryFrame {
        cpuHistory.append(snapshot.cpu.totalBusy)
        memoryHistory.append(snapshot.memory.usedFraction)
        netRxHistory.append(snapshot.network.rxBytesPerSec)
        netTxHistory.append(snapshot.network.txBytesPerSec)

        if let p = snapshot.power, p.status.freshness == .live {
            let stamp = p.status.updatedMonotonicNs ?? snapshot.monotonicNs
            if lastPowerUpdatedNs != stamp {
                lastPowerUpdatedNs = stamp
                if let w = p.batteryWatts { powerWattsHistory.append(w) }
                if let sw = p.systemWatts { powerSystemWattsHistory.append(sw) }
            }
        }

        if let st = snapshot.storage, st.ioAvailable, !st.isIOBaseline, st.status.freshness == .live {
            let stamp = st.status.updatedMonotonicNs ?? snapshot.monotonicNs
            if lastStorageUpdatedNs != stamp {
                lastStorageUpdatedNs = stamp
                diskReadHistory.append(st.readBytesPerSec)
                diskWriteHistory.append(st.writeBytesPerSec)
            }
        }

        if let nr = snapshot.networkRoute, nr.linkState != .offline, nr.rttFreshness == .live, let ms = nr.rttMs {
            if let genAt = nr.rttGeneratedAtUnixSeconds {
                if lastRttGeneratedAt != genAt {
                    lastRttGeneratedAt = genAt
                    netRttHistory.append(ms)
                }
            } else if lastRttFallbackValue != ms {
                lastRttFallbackValue = ms
                netRttHistory.append(ms)
            }
        }

        return TelemetryFrame(
            snapshot: snapshot,
            cpuHistory: cpuHistory.orderedElements(),
            memoryHistory: memoryHistory.orderedElements(),
            netRxHistory: netRxHistory.orderedElements(),
            netTxHistory: netTxHistory.orderedElements(),
            powerWattsHistory: powerWattsHistory.orderedElements(),
            powerSystemWattsHistory: powerSystemWattsHistory.orderedElements(),
            diskReadHistory: diskReadHistory.orderedElements(),
            diskWriteHistory: diskWriteHistory.orderedElements(),
            netRttHistory: netRttHistory.orderedElements(),
            packError: packError,
            ignoredProcessKeys: ignoredProcessKeys,
            aiQuotasDisplay: aiQuotasDisplay
        )
    }

    public static func replayFrames(
        _ snapshots: [TelemetrySnapshot],
        historyCapacity: Int = 256,
        aiQuotasDisplay: AIQuotasDisplayMode = .used
    ) -> [TelemetryFrame] {
        var replayer = TelemetryTraceReplayer(historyCapacity: historyCapacity)
        return snapshots.map { replayer.ingest($0, aiQuotasDisplay: aiQuotasDisplay) }
    }

    public static func evaluate(
        snapshots: [TelemetrySnapshot],
        pack: CompiledPack,
        mode: PackMode,
        displaySize: PackSize,
        visibleRect: PackRect,
        backingScale: Double = 2.0,
        aiQuotasDisplay: AIQuotasDisplayMode = .used
    ) throws -> TelemetryTraceEvalResult {
        var replayer = TelemetryTraceReplayer(historyCapacity: 256)
        let ruleEvaluator = RuleEvaluator()
        var hiddenPanels = Set<String>()
        var plan = try PackCompiler.resolveLayout(
            pack: pack, mode: mode,
            displaySize: displaySize, visibleRect: visibleRect,
            backingScale: backingScale, hiddenPanels: hiddenPanels
        )

        struct ActivePanelStyle: Equatable {
            var chrome: ChromeStyle
            var border: RGBA8
            var accent: RGBA8
            var scrim: RGBA8
        }

        var journal = EventJournal()
        var lastAssessment = AttentionAssessment()
        var lastFrame: TelemetryFrame?
        var lastRuleEval = EvaluatedRules()
        var ruleActivations: [String: Int] = [:]
        var previousActiveStyle: [String: ActivePanelStyle] = [:]
        var ruleTransitions: [TelemetryTraceRuleTransition] = []
        var collapseTransitions = 0
        var projectedTableRows = 0
        var renderedTexts = 0
        var evalTimesUs: [Double] = []
        evalTimesUs.reserveCapacity(snapshots.count)

        for (index, snap) in snapshots.enumerated() {
            let startNs = DispatchTime.now().uptimeNanoseconds
            let frame = replayer.ingest(snap, aiQuotasDisplay: aiQuotasDisplay)
            let nextHidden = frame.hiddenPanels(
                for: pack,
                among: plan.collapsiblePanelIDs,
                preserving: hiddenPanels
            )
            if nextHidden != hiddenPanels {
                hiddenPanels = nextHidden
                collapseTransitions += 1
                plan = try PackCompiler.resolveLayout(
                    pack: pack, mode: mode,
                    displaySize: displaySize, visibleRect: visibleRect,
                    backingScale: backingScale, hiddenPanels: hiddenPanels
                )
            }

            let placedIDs = Set(plan.panels.map(\.panel.id))
            for collapsedID in previousActiveStyle.keys.sorted() where !placedIDs.contains(collapsedID) {
                if let prev = previousActiveStyle.removeValue(forKey: collapsedID) {
                    ruleTransitions.append(TelemetryTraceRuleTransition(
                        frameIndex: index,
                        monotonicNs: snap.monotonicNs,
                        panelID: collapsedID,
                        chrome: prev.chrome,
                        entered: false
                    ))
                }
            }

            let ruleEval = ruleEvaluator.evaluate(
                rules: pack.rules,
                sampleMonotonicNs: snap.monotonicNs,
                wallUnixSeconds: snap.wallUnixSeconds
            ) {
                frame.resolveMetric($0)
            }
            _ = journal.fold(frame: frame, evaluated: ruleEval)
            lastAssessment = AttentionAssessment.assess(frame: frame, evaluated: ruleEval)
            lastFrame = frame
            lastRuleEval = ruleEval

            for placed in plan.panels {
                let eff = ruleEval.effectivePanel(placed.panel)
                let isActive = eff != placed.panel
                if isActive {
                    ruleActivations[placed.panel.id, default: 0] += 1
                    let style = ActivePanelStyle(chrome: eff.chrome, border: eff.border, accent: eff.accent, scrim: eff.scrim)
                    if previousActiveStyle[placed.panel.id] != style {
                        previousActiveStyle[placed.panel.id] = style
                        ruleTransitions.append(TelemetryTraceRuleTransition(
                            frameIndex: index,
                            monotonicNs: snap.monotonicNs,
                            panelID: placed.panel.id,
                            chrome: eff.chrome,
                            entered: true
                        ))
                    }
                } else if let prev = previousActiveStyle.removeValue(forKey: placed.panel.id) {
                    ruleTransitions.append(TelemetryTraceRuleTransition(
                        frameIndex: index,
                        monotonicNs: snap.monotonicNs,
                        panelID: placed.panel.id,
                        chrome: prev.chrome,
                        entered: false
                    ))
                }

                for pw in placed.widgets {
                    switch pw.widget.kind {
                    case .text:
                        if let tmpl = pw.widget.template {
                            _ = tmpl.render { frame.resolveMetric($0) }
                            renderedTexts += 1
                        }
                    case .table:
                        let projected = TableProjector.project(
                            widget: pw.widget,
                            availableWidthPt: pw.rect.width,
                            frame: frame
                        )
                        projectedTableRows += projected.rows.count
                    default:
                        break
                    }
                }
            }
            let elapsedUs = Double(DispatchTime.now().uptimeNanoseconds &- startNs) / 1000.0
            evalTimesUs.append(elapsedUs)
        }

        let sorted = evalTimesUs.sorted()
        let avg = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        let p95 = nearestRankPercentile(sorted, fraction: 0.95)
        let finalHitMap = lastFrame.map { PeekHitMap.build(plan: plan, frame: $0, evaluated: lastRuleEval, backingScale: backingScale) } ?? PeekHitMap()
        return TelemetryTraceEvalResult(
            frameCount: snapshots.count,
            ruleActivations: ruleActivations,
            ruleTransitions: ruleTransitions,
            collapseTransitions: collapseTransitions,
            projectedTableRows: projectedTableRows,
            renderedTexts: renderedTexts,
            avgEvalUs: avg,
            p95EvalUs: p95,
            frameTimesUs: evalTimesUs,
            journalEvents: journal.events,
            finalAttention: lastAssessment.level,
            finalProvenance: lastAssessment.provenance,
            finalHitMap: finalHitMap
        )
    }
}
