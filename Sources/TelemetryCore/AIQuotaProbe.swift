import CoreFoundation
import Foundation

public enum AIQuotaProviderStatus: String, Equatable, Codable, Sendable {
    case ok, degraded, exhausted, relogin, error
}

public enum AIQuotaPaceLevel: String, Equatable, Codable, Sendable {
    case cool, onPace, elevated, hot, critical
}

public enum AIQuotaBurnState: Int, Equatable, Codable, Sendable {
    case nominal = 0, hot = 1, critical = 2, stale = 3, unavailable = 4
    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .hot: return "Hot"
        case .critical: return "Critical"
        case .stale: return "Stale"
        case .unavailable: return "Unavailable"
        }
    }
}

public struct RawAIQuotaProvider: Equatable, Codable, Sendable {
    public var id: String
    public var name: String
    public var window: String
    public var usedFraction: Double
    public var elapsedFraction: Double?
    public var windowSeconds: Double?
    public var weeklyUsedFraction: Double?
    public var resetAtUnixSeconds: Double?
    public var resetLabel: String?
    public var remainingUsd: Double?
    public var status: AIQuotaProviderStatus

    public init(
        id: String, name: String, window: String = "",
        usedFraction: Double, elapsedFraction: Double? = nil, windowSeconds: Double? = nil,
        weeklyUsedFraction: Double? = nil, resetAtUnixSeconds: Double? = nil,
        resetLabel: String? = nil, remainingUsd: Double? = nil,
        status: AIQuotaProviderStatus = .ok
    ) {
        self.id = id; self.name = name; self.window = window
        self.usedFraction = usedFraction; self.elapsedFraction = elapsedFraction
        self.windowSeconds = windowSeconds
        self.weeklyUsedFraction = weeklyUsedFraction; self.resetAtUnixSeconds = resetAtUnixSeconds
        self.resetLabel = resetLabel; self.remainingUsd = remainingUsd; self.status = status
    }
}

public struct RawAIQuotaFeed: Equatable, Codable, Sendable {
    public var generatedAtUnixSeconds: Double
    public var ttlSeconds: Double
    public var todayCostUsd: Double?
    public var todayTokens: Double?
    public var cacheHitFraction: Double?
    public var providers: [RawAIQuotaProvider]

    public init(
        generatedAtUnixSeconds: Double,
        ttlSeconds: Double = 300,
        todayCostUsd: Double? = nil,
        todayTokens: Double? = nil,
        cacheHitFraction: Double? = nil,
        providers: [RawAIQuotaProvider]
    ) {
        self.generatedAtUnixSeconds = generatedAtUnixSeconds
        self.ttlSeconds = ttlSeconds
        self.todayCostUsd = todayCostUsd
        self.todayTokens = todayTokens
        self.cacheHitFraction = cacheHitFraction
        self.providers = providers
    }
}

public enum RawAIQuotaSample: Equatable, Codable, Sendable {
    case loaded(RawAIQuotaFeed)
    case missing
    case permissionDenied(String)
    case invalid(String)
}

public struct AIQuotaProviderRow: Equatable, Codable, Sendable {
    public var id: String
    public var name: String
    public var window: String
    public var usedFraction: Double
    public var elapsedFraction: Double?
    public var weeklyUsedFraction: Double?
    public var paceDelta: Double?
    public var paceLevel: AIQuotaPaceLevel
    public var resetInSeconds: Double?
    public var resetLabel: String?
    public var remainingUsd: Double?
    public var status: AIQuotaProviderStatus

    public init(
        id: String, name: String, window: String, usedFraction: Double,
        elapsedFraction: Double? = nil, weeklyUsedFraction: Double? = nil,
        paceDelta: Double? = nil, paceLevel: AIQuotaPaceLevel,
        resetInSeconds: Double? = nil, resetLabel: String? = nil,
        remainingUsd: Double? = nil, status: AIQuotaProviderStatus = .ok
    ) {
        self.id = id; self.name = name; self.window = window; self.usedFraction = usedFraction
        self.elapsedFraction = elapsedFraction; self.weeklyUsedFraction = weeklyUsedFraction
        self.paceDelta = paceDelta; self.paceLevel = paceLevel
        self.resetInSeconds = resetInSeconds; self.resetLabel = resetLabel
        self.remainingUsd = remainingUsd; self.status = status
    }
}

public struct AIQuotaSnapshot: Equatable, Codable, Sendable {
    public var providers: [AIQuotaProviderRow]
    public var burnState: AIQuotaBurnState
    public var maxUsedFraction: Double?
    public var maxPaceDelta: Double?
    public var hotProviderCount: Int
    public var topProviderName: String?
    public var topProviderUsedFraction: Double?
    public var todayCostUsd: Double?
    public var todayTokens: Double?
    public var cacheHitFraction: Double?
    public var generatedAtUnixSeconds: Double?
    public var ttlSeconds: Double?
    public var feedAgeSeconds: Double?
    public var errorReason: String?
    public var status: DomainStatus

    public init(
        providers: [AIQuotaProviderRow] = [],
        burnState: AIQuotaBurnState = .unavailable,
        maxUsedFraction: Double? = nil,
        maxPaceDelta: Double? = nil,
        hotProviderCount: Int = 0,
        topProviderName: String? = nil,
        topProviderUsedFraction: Double? = nil,
        todayCostUsd: Double? = nil,
        todayTokens: Double? = nil,
        cacheHitFraction: Double? = nil,
        generatedAtUnixSeconds: Double? = nil,
        ttlSeconds: Double? = nil,
        feedAgeSeconds: Double? = nil,
        errorReason: String? = nil,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.providers = providers; self.burnState = burnState
        self.maxUsedFraction = maxUsedFraction; self.maxPaceDelta = maxPaceDelta
        self.hotProviderCount = hotProviderCount; self.topProviderName = topProviderName
        self.topProviderUsedFraction = topProviderUsedFraction
        self.todayCostUsd = todayCostUsd; self.todayTokens = todayTokens
        self.cacheHitFraction = cacheHitFraction
        self.generatedAtUnixSeconds = generatedAtUnixSeconds; self.ttlSeconds = ttlSeconds
        self.feedAgeSeconds = feedAgeSeconds; self.errorReason = errorReason
        self.status = status
    }
}

public enum AIQuotaProbeLogic {
    public static let maxProviders = 16
    public static let defaultTTLSeconds = 300.0
    public static let minTTLSeconds = 10.0
    public static let maxTTLSeconds = 86_400.0
    public static let maxFutureSkewSeconds = 300.0

    public static func sanitize(_ text: String, maxLength: Int = 48) -> String {
        let stripped = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? UnicodeScalar(32)! : scalar
        }))
        let collapsed = stripped.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength))
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else {
            return nil
        }
        return n.doubleValue
    }

    private static func clampFraction(_ value: Double) -> Double {
        min(1.0, max(0.0, value))
    }

    public static func parse(data: Data) -> Result<RawAIQuotaFeed, FeedParseError> {
        guard data.count <= HardenedFeedReader.maxFeedBytes else {
            return .failure(FeedParseError("Feed exceeds 64 KiB limit"))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(FeedParseError("Malformed JSON"))
        }
        guard let root = rawObj as? [String: Any] else {
            return .failure(FeedParseError("Root must be a JSON object"))
        }
        guard let version = finiteDouble(root["schemaVersion"]), version == 1 else {
            return .failure(FeedParseError("schemaVersion must be 1"))
        }
        guard let generatedAt = finiteDouble(root["generatedAt"]), generatedAt > 0, generatedAt < 1e12 else {
            return .failure(FeedParseError("generatedAt must be a positive Unix timestamp"))
        }
        let ttlRaw = finiteDouble(root["ttlSeconds"]) ?? defaultTTLSeconds
        let ttl = min(maxTTLSeconds, max(minTTLSeconds, ttlRaw))

        let todayCost = finiteDouble(root["todayCostUsd"]).flatMap { ($0 >= 0 && $0 <= 1_000_000) ? $0 : nil }
        let todayTokens = finiteDouble(root["todayTokens"]).flatMap { ($0 >= 0 && $0 <= 1e15) ? $0 : nil }
        let cacheHit = finiteDouble(root["cacheHitFraction"]).map(clampFraction)

        guard let rawProviders = root["providers"] as? [Any] else {
            return .failure(FeedParseError("providers must be an array"))
        }
        var providers: [RawAIQuotaProvider] = []
        providers.reserveCapacity(min(rawProviders.count, maxProviders))
        for item in rawProviders.prefix(maxProviders) {
            guard let dict = item as? [String: Any] else { continue }
            guard let rawName = dict["name"] as? String else { continue }
            let name = sanitize(rawName, maxLength: 36)
            guard !name.isEmpty else { continue }
            guard let rawUsed = finiteDouble(dict["usedFraction"]) else { continue }
            let used = clampFraction(rawUsed)

            let idRaw = (dict["id"] as? String).map { sanitize($0, maxLength: 36) }
            let id = (idRaw?.isEmpty == false) ? idRaw! : name.lowercased()
            let window = (dict["window"] as? String).map { sanitize($0, maxLength: 12) } ?? ""
            let elapsed = finiteDouble(dict["elapsedFraction"]).map(clampFraction)
            let windowSec = finiteDouble(dict["windowSeconds"]).flatMap { ($0 >= 60 && $0 <= 31_536_000) ? $0 : nil }
            let weekly = finiteDouble(dict["weeklyUsedFraction"]).map(clampFraction)
            let resetAt = finiteDouble(dict["resetAt"]).flatMap { ($0 > 0 && $0 < 1e12) ? $0 : nil }
            let resetLabel = (dict["resetLabel"] as? String).map { sanitize($0, maxLength: 20) }.flatMap { $0.isEmpty ? nil : $0 }
            let remainingUsd = finiteDouble(dict["remainingUsd"]).flatMap { ($0 >= 0 && $0 <= 1_000_000) ? $0 : nil }
            let statusStr = (dict["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "ok"
            let status = AIQuotaProviderStatus(rawValue: statusStr) ?? .degraded

            providers.append(RawAIQuotaProvider(
                id: id, name: name, window: window,
                usedFraction: used, elapsedFraction: elapsed, windowSeconds: windowSec,
                weeklyUsedFraction: weekly, resetAtUnixSeconds: resetAt, resetLabel: resetLabel,
                remainingUsd: remainingUsd, status: status
            ))
        }

        return .success(RawAIQuotaFeed(
            generatedAtUnixSeconds: generatedAt,
            ttlSeconds: ttl,
            todayCostUsd: todayCost,
            todayTokens: todayTokens,
            cacheHitFraction: cacheHit,
            providers: providers
        ))
    }

    public static func classifyPace(
        usedFraction: Double,
        paceDelta: Double?,
        status: AIQuotaProviderStatus
    ) -> AIQuotaPaceLevel {
        if status == .error || status == .relogin || status == .exhausted || usedFraction >= 0.95 {
            return .critical
        }
        if status == .degraded || usedFraction >= 0.82 || (paceDelta ?? 0) > 0.22 {
            return .hot
        }
        if let delta = paceDelta {
            if delta > 0.10 { return .elevated }
            if delta < -0.10 { return .cool }
        }
        return .onPace
    }

    private static func severityRank(_ row: AIQuotaProviderRow) -> Int {
        switch row.paceLevel {
        case .critical: return 4
        case .hot: return 3
        case .elevated: return 2
        case .onPace: return 1
        case .cool: return 0
        }
    }

    public static func buildSnapshot(
        raw: RawAIQuotaSample,
        monotonicNs: UInt64,
        wallUnixSeconds: Double?
    ) -> AIQuotaSnapshot {
        switch raw {
        case .missing:
            return AIQuotaSnapshot(
                burnState: .unavailable,
                errorReason: nil,
                status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
            )
        case .permissionDenied(let reason):
            return AIQuotaSnapshot(
                burnState: .unavailable,
                errorReason: sanitize(reason, maxLength: 64),
                status: DomainStatus(freshness: .permissionDenied, updatedMonotonicNs: monotonicNs)
            )
        case .invalid(let reason):
            return AIQuotaSnapshot(
                burnState: .unavailable,
                errorReason: sanitize(reason, maxLength: 64),
                status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
            )
        case .loaded(let feed):
            let ageSeconds: Double?
            let isStale: Bool
            if let wall = wallUnixSeconds, wall.isFinite {
                let rawAge = wall - feed.generatedAtUnixSeconds
                if rawAge < -maxFutureSkewSeconds {
                    ageSeconds = nil
                    isStale = true
                } else {
                    ageSeconds = max(0, rawAge)
                    isStale = rawAge > feed.ttlSeconds
                }
            } else {
                ageSeconds = nil
                isStale = false
            }

            var rows: [AIQuotaProviderRow] = []
            rows.reserveCapacity(feed.providers.count)
            var maxUsed: Double?
            var maxPace: Double?
            var hotCount = 0
            var topRow: AIQuotaProviderRow?

            for p in feed.providers {
                let used = clampFraction(p.usedFraction)
                let derivedElapsed: Double?
                if let explicit = p.elapsedFraction {
                    derivedElapsed = clampFraction(explicit)
                } else if let resetAt = p.resetAtUnixSeconds, let winSec = p.windowSeconds, winSec > 0,
                          let wall = wallUnixSeconds, wall.isFinite, wall < resetAt {
                    let windowStart = resetAt - winSec
                    derivedElapsed = clampFraction((wall - windowStart) / winSec)
                } else {
                    derivedElapsed = nil
                }
                let weekly = p.weeklyUsedFraction.map(clampFraction)
                let paceDelta = derivedElapsed.map { used - $0 }
                let paceLevel = classifyPace(usedFraction: used, paceDelta: paceDelta, status: p.status)
                let resetIn: Double?
                if let resetAt = p.resetAtUnixSeconds, let wall = wallUnixSeconds, wall.isFinite {
                    resetIn = max(0, resetAt - wall)
                } else {
                    resetIn = nil
                }
                let row = AIQuotaProviderRow(
                    id: p.id, name: p.name, window: p.window,
                    usedFraction: used, elapsedFraction: derivedElapsed, weeklyUsedFraction: weekly,
                    paceDelta: paceDelta, paceLevel: paceLevel,
                    resetInSeconds: resetIn, resetLabel: p.resetLabel,
                    remainingUsd: p.remainingUsd, status: p.status
                )
                rows.append(row)
                if maxUsed == nil || used > maxUsed! { maxUsed = used }
                if let d = paceDelta, (maxPace == nil || d > maxPace!) { maxPace = d }
                if paceLevel == .hot || paceLevel == .critical { hotCount += 1 }
                if let currentTop = topRow {
                    let r1 = severityRank(row), r0 = severityRank(currentTop)
                    if r1 > r0 || (r1 == r0 && row.usedFraction > currentTop.usedFraction) {
                        topRow = row
                    }
                } else {
                    topRow = row
                }
            }

            let burnState: AIQuotaBurnState
            if isStale {
                burnState = .stale
            } else if rows.contains(where: { $0.paceLevel == .critical }) {
                burnState = .critical
            } else if rows.contains(where: { $0.paceLevel == .hot }) {
                burnState = .hot
            } else {
                burnState = .nominal
            }

            return AIQuotaSnapshot(
                providers: rows,
                burnState: burnState,
                maxUsedFraction: maxUsed,
                maxPaceDelta: maxPace,
                hotProviderCount: hotCount,
                topProviderName: topRow?.name,
                topProviderUsedFraction: topRow?.usedFraction,
                todayCostUsd: feed.todayCostUsd,
                todayTokens: feed.todayTokens,
                cacheHitFraction: feed.cacheHitFraction,
                generatedAtUnixSeconds: feed.generatedAtUnixSeconds,
                ttlSeconds: feed.ttlSeconds,
                feedAgeSeconds: ageSeconds,
                errorReason: nil,
                status: DomainStatus(freshness: isStale ? .stale : .live, updatedMonotonicNs: monotonicNs)
            )
        }
    }
}

public final class DarwinAIQuotaProbe {
    public static let feedFilename = "ai-quotas.json"
    private let directoryPath: String
    private let lock = NSLock()
    private var cachedFingerprint: FeedFileFingerprint?
    private var cachedSample: RawAIQuotaSample?

    public init(directoryURL: URL = HardenedFeedReader.defaultFeedsDirectory()) {
        self.directoryPath = directoryURL.path
    }

    public func resetCache() {
        lock.lock()
        cachedFingerprint = nil
        cachedSample = nil
        lock.unlock()
    }

    public func readRawAIQuotas() -> RawAIQuotaSample {
        lock.lock()
        let prevFp = cachedFingerprint
        let prevSample = cachedSample
        lock.unlock()

        switch HardenedFeedReader.read(directoryPath: directoryPath, filename: Self.feedFilename, previousFingerprint: prevFp) {
        case .unchanged:
            if let prevSample { return prevSample }
            // Fallback if cache was cleared concurrently
            return readFresh()
        case .data(let data, let fp):
            let parsed: RawAIQuotaSample
            switch AIQuotaProbeLogic.parse(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock()
            cachedFingerprint = fp
            cachedSample = parsed
            lock.unlock()
            return parsed
        case .missing:
            resetCache()
            return .missing
        case .permissionDenied(let reason):
            resetCache()
            return .permissionDenied(reason)
        case .tooLarge:
            resetCache()
            return .invalid("Feed exceeds 64 KiB limit")
        case .ioError(let code):
            resetCache()
            return .invalid("Read error (\(code))")
        }
    }

    private func readFresh() -> RawAIQuotaSample {
        resetCache()
        switch HardenedFeedReader.read(directoryPath: directoryPath, filename: Self.feedFilename, previousFingerprint: nil) {
        case .data(let data, let fp):
            let parsed: RawAIQuotaSample
            switch AIQuotaProbeLogic.parse(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock()
            cachedFingerprint = fp
            cachedSample = parsed
            lock.unlock()
            return parsed
        case .unchanged:
            return .missing
        case .missing:
            return .missing
        case .permissionDenied(let reason):
            return .permissionDenied(reason)
        case .tooLarge:
            return .invalid("Feed exceeds 64 KiB limit")
        case .ioError(let code):
            return .invalid("Read error (\(code))")
        }
    }
}
