import CoreFoundation
import Foundation

public enum DevBuildActivityState: String, Equatable, Codable, Sendable {
    case hot, running, idle

    public var pillLabel: String {
        switch self {
        case .hot: return "HOT"
        case .running: return "RUN"
        case .idle: return "IDLE"
        }
    }

    public var severity: Int {
        switch self {
        case .hot: return 2
        case .running: return 1
        case .idle: return 0
        }
    }
}

public enum DevBuildFleetState: Int, Equatable, Codable, Sendable {
    case idle = 0, building = 1, hot = 2, sampling = 3, unavailable = 4

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .building: return "Building"
        case .hot: return "Hot"
        case .sampling: return "Sampling"
        case .unavailable: return "Unavailable"
        }
    }
}

public struct DevBuildRow: Equatable, Codable, Sendable {
    public var toolchain: String
    public var repo: String
    public var workerCount: Int
    public var state: DevBuildActivityState
    public var cpuPercent: Double
    public var footprintBytes: UInt64
    public var elapsedSeconds: Double
    /// Distinct full-CWD group key so concurrent builds using the same toolchain in different
    /// folders with matching basenames never collide on HitMap row IDs.
    public var groupKey: String?

    public init(
        toolchain: String, repo: String, workerCount: Int = 1,
        state: DevBuildActivityState, cpuPercent: Double, footprintBytes: UInt64, elapsedSeconds: Double,
        groupKey: String? = nil
    ) {
        self.toolchain = toolchain; self.repo = repo; self.workerCount = workerCount
        self.state = state; self.cpuPercent = cpuPercent; self.footprintBytes = footprintBytes
        self.elapsedSeconds = elapsedSeconds; self.groupKey = groupKey
    }

    private enum CodingKeys: String, CodingKey {
        case toolchain, repo, workerCount, state, cpuPercent, footprintBytes, elapsedSeconds, groupKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.toolchain = try c.decode(String.self, forKey: .toolchain)
        self.repo = try c.decode(String.self, forKey: .repo)
        self.workerCount = try c.decodeIfPresent(Int.self, forKey: .workerCount) ?? 1
        self.state = try c.decode(DevBuildActivityState.self, forKey: .state)
        self.cpuPercent = try c.decode(Double.self, forKey: .cpuPercent)
        self.footprintBytes = try c.decode(UInt64.self, forKey: .footprintBytes)
        self.elapsedSeconds = try c.decode(Double.self, forKey: .elapsedSeconds)
        self.groupKey = try c.decodeIfPresent(String.self, forKey: .groupKey)
    }

    public var displayToolchain: String {
        workerCount > 1 ? "\(toolchain) x\(workerCount)" : toolchain
    }
}

public struct RawDevPulseFeed: Equatable, Codable, Sendable {
    public var generatedAtUnixSeconds: Double
    public var ttlSeconds: Double
    public var containerRuntime: String?
    public var runningContainers: Int?
    public var containerMemBytes: UInt64?
    public var worktreeCount: Int?
    public var dirtyWorktreeCount: Int?

    public init(
        generatedAtUnixSeconds: Double, ttlSeconds: Double = 120,
        containerRuntime: String? = nil, runningContainers: Int? = nil, containerMemBytes: UInt64? = nil,
        worktreeCount: Int? = nil, dirtyWorktreeCount: Int? = nil
    ) {
        self.generatedAtUnixSeconds = generatedAtUnixSeconds; self.ttlSeconds = ttlSeconds
        self.containerRuntime = containerRuntime; self.runningContainers = runningContainers
        self.containerMemBytes = containerMemBytes
        self.worktreeCount = worktreeCount; self.dirtyWorktreeCount = dirtyWorktreeCount
    }
}

public enum RawDevPulseFeedSample: Equatable, Codable, Sendable {
    case loaded(RawDevPulseFeed)
    case missing
    case permissionDenied(String)
    case invalid(String)
}

public struct DevPulseSnapshot: Equatable, Codable, Sendable {
    public var builds: [DevBuildRow]
    public var totalBuildJobs: Int
    public var buildState: DevBuildFleetState
    public var totalBuildBusyCores: Double
    public var containerRuntime: String?
    public var runningContainers: Int?
    public var containerMemBytes: UInt64?
    public var worktreeCount: Int?
    public var dirtyWorktreeCount: Int?
    public var feedFreshness: SampleFreshness
    public var status: DomainStatus

    public init(
        builds: [DevBuildRow] = [],
        totalBuildJobs: Int? = nil,
        buildState: DevBuildFleetState = .unavailable,
        totalBuildBusyCores: Double = 0,
        containerRuntime: String? = nil,
        runningContainers: Int? = nil,
        containerMemBytes: UInt64? = nil,
        worktreeCount: Int? = nil,
        dirtyWorktreeCount: Int? = nil,
        feedFreshness: SampleFreshness = .unavailable,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.builds = builds
        self.totalBuildJobs = totalBuildJobs ?? builds.reduce(0) { $0 + $1.workerCount }
        self.buildState = buildState
        self.totalBuildBusyCores = totalBuildBusyCores
        self.containerRuntime = containerRuntime
        self.runningContainers = runningContainers
        self.containerMemBytes = containerMemBytes
        self.worktreeCount = worktreeCount
        self.dirtyWorktreeCount = dirtyWorktreeCount
        self.feedFreshness = feedFreshness
        self.status = status
    }
}

public enum DevPulseProbeLogic {
    public static let defaultTTLSeconds = 120.0
    public static let minTTLSeconds = 10.0
    public static let maxTTLSeconds = 86_400.0
    public static let maxFutureSkewSeconds = 300.0

    public static func sanitize(_ text: String, maxLength: Int = 36) -> String {
        CodingAgentProbeLogic.sanitize(text, maxLength: maxLength)
    }

    public static func normalizeBinaryName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip nix-darwin/Home Manager wrapProgram wrapper naming (e.g. ".cargo-wrapped" -> "cargo")
        if name.hasPrefix(".") && name.hasSuffix("-wrapped") && name.count > 9 {
            name = String(name.dropFirst().dropLast(8))
        }
        return name
    }

    private static let directToolchains: [String: String] = [
        "swift-frontend": "swift-frontend",
        "swiftc": "swiftc",
        "swift-build": "swift-build",
        "swift-test": "swift-test",
        "xcodebuild": "xcodebuild",
        "clang": "clang",
        "clang++": "clang++",
        "ld": "ld",
        "lld": "lld",
        "rustc": "rustc",
        "cargo": "cargo",
        "zig": "zig",
        "go": "go",
        "cmake": "cmake",
        "ninja": "ninja",
        "make": "make",
        "gmake": "make",
        "bazel": "bazel",
        "gradle": "gradle",
        "javac": "javac",
        "esbuild": "esbuild",
        "nix-build": "nix-build",
        "pytest": "pytest",
    ]

    public static func classifyDirectToolchain(processName: String) -> String? {
        let norm = normalizeBinaryName(processName)
        return directToolchains[norm]
    }

    /// Classifies script-wrapped build/test tools from bounded `argv` tokens (never `envp`).
    public static func classifyWrappedToolchain(argvPrefix: [String]) -> String? {
        guard argvPrefix.count >= 2 else { return nil }
        for arg in argvPrefix.dropFirst().prefix(3) {
            if arg.hasPrefix("-") { continue }
            let lower = arg.lowercased()
            let base = (lower as NSString).lastPathComponent
            if base == "tsc" || base == "tsc.js" || lower.contains("node_modules/typescript/bin/tsc") {
                return "tsc"
            }
            if base == "vite" || base == "vite.js" || lower.contains("node_modules/vite/bin/") {
                return "vite"
            }
            if base == "vitest" || base == "vitest.mjs" || lower.contains("node_modules/vitest/") {
                return "vitest"
            }
            if base == "jest" || base == "jest.js" || lower.contains("node_modules/jest/bin/") {
                return "jest"
            }
            if base == "webpack" || base == "webpack.js" || lower.contains("node_modules/webpack/bin/") {
                return "webpack"
            }
            if base == "turbo" || lower.contains("node_modules/turbo/bin/") {
                return "turbo"
            }
            if base == "pytest" || base == "pytest.py" {
                return "pytest"
            }
            break
        }
        return nil
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else {
            return nil
        }
        return n.doubleValue
    }

    public static func parseFeed(data: Data) -> Result<RawDevPulseFeed, FeedParseError> {
        guard data.count <= HardenedFeedReader.maxFeedBytes else {
            return .failure(FeedParseError("Dev pulse feed exceeds 64 KiB limit"))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(FeedParseError("Malformed dev pulse feed JSON"))
        }
        guard let root = rawObj as? [String: Any] else {
            return .failure(FeedParseError("Dev pulse feed root must be an object"))
        }
        guard let version = finiteDouble(root["schemaVersion"]), version == 1 else {
            return .failure(FeedParseError("Dev pulse feed schemaVersion must be 1"))
        }
        guard let generatedAt = finiteDouble(root["generatedAt"]), generatedAt > 0, generatedAt < 1e12 else {
            return .failure(FeedParseError("Dev pulse feed generatedAt must be a positive Unix timestamp"))
        }
        let ttlRaw = finiteDouble(root["ttlSeconds"]) ?? defaultTTLSeconds
        let ttl = min(maxTTLSeconds, max(minTTLSeconds, ttlRaw))

        let runtime = (root["containerRuntime"] as? String).map { sanitize($0, maxLength: 24) }.flatMap { $0.isEmpty ? nil : $0 }
        let containers = finiteDouble(root["runningContainers"]).flatMap { ($0 >= 0 && $0 <= 10_000) ? Int($0.rounded()) : nil }
        let memBytes = finiteDouble(root["containerMemBytes"]).flatMap { ($0 >= 0 && $0 <= 1e15) ? UInt64($0.rounded()) : nil }
        let worktrees = finiteDouble(root["worktreeCount"]).flatMap { ($0 >= 0 && $0 <= 10_000) ? Int($0.rounded()) : nil }
        let dirty = finiteDouble(root["dirtyWorktreeCount"]).flatMap { ($0 >= 0 && $0 <= 10_000) ? Int($0.rounded()) : nil }
        let clampedDirty = (worktrees != nil && dirty != nil) ? min(worktrees!, dirty!) : dirty

        return .success(RawDevPulseFeed(
            generatedAtUnixSeconds: generatedAt,
            ttlSeconds: ttl,
            containerRuntime: runtime,
            runningContainers: containers,
            containerMemBytes: memBytes,
            worktreeCount: worktrees,
            dirtyWorktreeCount: clampedDirty
        ))
    }

    public static func evaluateFeed(
        sample: RawDevPulseFeedSample?,
        wallUnixSeconds: Double?
    ) -> (feed: RawDevPulseFeed?, freshness: SampleFreshness) {
        guard let sample else { return (nil, .unavailable) }
        switch sample {
        case .missing, .invalid:
            return (nil, .unavailable)
        case .permissionDenied:
            return (nil, .permissionDenied)
        case .loaded(let feed):
            let isStale: Bool
            if let wall = wallUnixSeconds, wall.isFinite {
                let rawAge = wall - feed.generatedAtUnixSeconds
                isStale = rawAge < -maxFutureSkewSeconds || rawAge > feed.ttlSeconds
            } else {
                isStale = false
            }
            return (isStale ? nil : feed, isStale ? .stale : .live)
        }
    }

    public static func summarize(
        groupedBuilds: [DevBuildRow],
        displayLimit: Int = 16,
        processStatus: DomainStatus,
        isBaseline: Bool,
        feedSample: RawDevPulseFeedSample?,
        wallUnixSeconds: Double?
    ) -> DevPulseSnapshot {
        let evalFeed = evaluateFeed(sample: feedSample, wallUnixSeconds: wallUnixSeconds)
        let f = evalFeed.feed

        if processStatus.freshness == .permissionDenied || processStatus.freshness == .unavailable {
            return DevPulseSnapshot(
                builds: [], totalBuildJobs: 0, buildState: .unavailable, totalBuildBusyCores: 0,
                containerRuntime: f?.containerRuntime, runningContainers: f?.runningContainers,
                containerMemBytes: f?.containerMemBytes, worktreeCount: f?.worktreeCount,
                dirtyWorktreeCount: f?.dirtyWorktreeCount, feedFreshness: evalFeed.freshness,
                status: processStatus
            )
        }
        if isBaseline || processStatus.freshness == .baseline {
            return DevPulseSnapshot(
                builds: [], totalBuildJobs: 0, buildState: .sampling, totalBuildBusyCores: 0,
                containerRuntime: f?.containerRuntime, runningContainers: f?.runningContainers,
                containerMemBytes: f?.containerMemBytes, worktreeCount: f?.worktreeCount,
                dirtyWorktreeCount: f?.dirtyWorktreeCount, feedFreshness: evalFeed.freshness,
                status: processStatus
            )
        }

        let totalJobs = groupedBuilds.reduce(0) { $0 + $1.workerCount }
        let totalCores = groupedBuilds.reduce(0.0) { $0 + $1.cpuPercent } / 100.0
        let buildState: DevBuildFleetState
        if groupedBuilds.contains(where: { $0.state == .hot }) || totalCores >= 2.0 {
            buildState = .hot
        } else if groupedBuilds.contains(where: { $0.state == .running }) {
            buildState = .building
        } else {
            buildState = .idle
        }

        return DevPulseSnapshot(
            builds: Array(groupedBuilds.prefix(max(0, displayLimit))),
            totalBuildJobs: totalJobs,
            buildState: buildState,
            totalBuildBusyCores: totalCores,
            containerRuntime: f?.containerRuntime,
            runningContainers: f?.runningContainers,
            containerMemBytes: f?.containerMemBytes,
            worktreeCount: f?.worktreeCount,
            dirtyWorktreeCount: f?.dirtyWorktreeCount,
            feedFreshness: evalFeed.freshness,
            status: processStatus
        )
    }
}

public final class DarwinDevPulseFeedProbe {
    public static let feedFilename = "dev-pulse.json"
    private let directoryPath: String
    private let lock = NSLock()
    private var cachedFingerprint: FeedFileFingerprint?
    private var cachedSample: RawDevPulseFeedSample?

    public init(directoryURL: URL = HardenedFeedReader.defaultFeedsDirectory()) {
        self.directoryPath = directoryURL.path
    }

    public func readRawDevPulseFeed() -> RawDevPulseFeedSample {
        lock.lock()
        let prevFp = cachedFingerprint
        let prevSample = cachedSample
        lock.unlock()

        switch HardenedFeedReader.read(directoryPath: directoryPath, filename: Self.feedFilename, previousFingerprint: prevFp) {
        case .unchanged:
            if let prevSample { return prevSample }
            return readFresh()
        case .data(let data, let fp):
            let parsed: RawDevPulseFeedSample
            switch DevPulseProbeLogic.parseFeed(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock()
            cachedFingerprint = fp
            cachedSample = parsed
            lock.unlock()
            return parsed
        case .missing:
            clearCache(); return .missing
        case .permissionDenied(let reason):
            clearCache(); return .permissionDenied(reason)
        case .tooLarge:
            clearCache(); return .invalid("Dev pulse feed exceeds 64 KiB limit")
        case .ioError(let code):
            clearCache(); return .invalid("Dev pulse read error (\(code))")
        }
    }

    private func clearCache() {
        lock.lock(); cachedFingerprint = nil; cachedSample = nil; lock.unlock()
    }

    private func readFresh() -> RawDevPulseFeedSample {
        clearCache()
        switch HardenedFeedReader.read(directoryPath: directoryPath, filename: Self.feedFilename, previousFingerprint: nil) {
        case .data(let data, let fp):
            let parsed: RawDevPulseFeedSample
            switch DevPulseProbeLogic.parseFeed(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock(); cachedFingerprint = fp; cachedSample = parsed; lock.unlock()
            return parsed
        case .unchanged, .missing: return .missing
        case .permissionDenied(let reason): return .permissionDenied(reason)
        case .tooLarge: return .invalid("Dev pulse feed exceeds 64 KiB limit")
        case .ioError(let code): return .invalid("Dev pulse read error (\(code))")
        }
    }
}
