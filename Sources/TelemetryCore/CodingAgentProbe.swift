import CoreFoundation
import Foundation

public enum CodingAgentKind: String, Equatable, Codable, Sendable {
    case agy, claude, codex, pi, opencode, aider, cursorAgent = "cursor-agent"

    public var displayName: String {
        switch self {
        case .agy: return "agy"
        case .claude: return "claude"
        case .codex: return "codex"
        case .pi: return "pi"
        case .opencode: return "opencode"
        case .aider: return "aider"
        case .cursorAgent: return "cursor-agent"
        }
    }

    public static func parse(_ raw: String) -> CodingAgentKind? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "agy", "antigravity": return .agy
        case "claude", "claude-code": return .claude
        case "codex": return .codex
        case "pi": return .pi
        case "opencode": return .opencode
        case "aider": return .aider
        case "cursor-agent", "cursor": return .cursorAgent
        default: return nil
        }
    }
}

/// Honesty tier indicating whether an agent row's activity state comes from
/// Tier 1 (zero-config process heuristic) or Tier 2 (opt-in structured hook event).
public enum CodingAgentSignalSource: String, Equatable, Codable, Sendable {
    case heuristic
    case hook

    public var badgeLabel: String {
        switch self {
        case .heuristic: return "EST"
        case .hook: return "HOOK"
        }
    }
}

public enum CodingAgentActivityState: String, Equatable, Codable, Sendable {
    case active, running, waiting, idle, stalled
    case input, error, approval

    public var pillLabel: String {
        switch self {
        case .approval: return "APPROVAL"
        case .error: return "ERROR"
        case .stalled: return "STALLED"
        case .input: return "INPUT"
        case .running: return "RUNNING"
        case .active: return "THINKING"
        case .waiting: return "WAITING"
        case .idle: return "IDLE"
        }
    }

    public var severity: Int {
        switch self {
        case .approval: return 7
        case .error: return 6
        case .stalled: return 5
        case .input: return 4
        case .running: return 3
        case .active: return 2
        case .waiting: return 1
        case .idle: return 0
        }
    }
}

public enum CodingAgentFleetState: Int, Equatable, Codable, Sendable {
    case clear = 0, idle = 1, waiting = 2, active = 3, stalled = 4, sampling = 5, unavailable = 6
    case approval = 7, error = 8

    public var label: String {
        switch self {
        case .clear: return "Clear"
        case .idle: return "Idle"
        case .waiting: return "Waiting"
        case .active: return "Active"
        case .stalled: return "Stalled"
        case .approval: return "Approval"
        case .error: return "Error"
        case .sampling: return "Sampling"
        case .unavailable: return "Unavailable"
        }
    }
}

/// Wire state reported by external agent hooks into `~/.config/underlay/feeds/agent-events.json`.
public enum AgentHookEventState: String, CaseIterable, Equatable, Codable, Sendable {
    case thinking
    case tool
    case waitingApproval = "waiting_approval"
    case waitingInput = "waiting_input"
    case idle
    case error
    case done

    public var activityState: CodingAgentActivityState? {
        switch self {
        case .thinking: return .active
        case .tool: return .running
        case .waitingApproval: return .approval
        case .waitingInput: return .input
        case .idle: return .idle
        case .error: return .error
        case .done: return nil
        }
    }

    public static func parse(_ raw: String) -> AgentHookEventState? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = AgentHookEventState(rawValue: lower) { return exact }
        switch lower {
        case "approval", "permission", "needs_approval": return .waitingApproval
        case "input", "waiting", "awaiting_input": return .waitingInput
        case "running", "tool_use": return .tool
        case "active": return .thinking
        case "failed", "err": return .error
        case "finished", "ended", "exit", "exited": return .done
        default: return nil
        }
    }
}

public struct RawAgentEventEntry: Equatable, Codable, Sendable {
    public var sessionId: String
    public var agent: CodingAgentKind
    public var pid: Int32?
    public var startAbstime: UInt64?
    public var worktree: String?
    public var state: AgentHookEventState
    public var toolName: String?
    public var summary: String?
    public var updatedAtUnixSeconds: Double
    public var ttlSeconds: Double

    public init(
        sessionId: String,
        agent: CodingAgentKind,
        pid: Int32? = nil,
        startAbstime: UInt64? = nil,
        worktree: String? = nil,
        state: AgentHookEventState,
        toolName: String? = nil,
        summary: String? = nil,
        updatedAtUnixSeconds: Double,
        ttlSeconds: Double = CodingAgentProbeLogic.defaultHookTTLSeconds
    ) {
        self.sessionId = sessionId
        self.agent = agent
        self.pid = pid
        self.startAbstime = startAbstime
        self.worktree = worktree
        self.state = state
        self.toolName = toolName
        self.summary = summary
        self.updatedAtUnixSeconds = updatedAtUnixSeconds
        self.ttlSeconds = ttlSeconds
    }
}

public struct RawAgentEventFeed: Equatable, Codable, Sendable {
    public var generatedAtUnixSeconds: Double
    public var sessions: [RawAgentEventEntry]

    public init(generatedAtUnixSeconds: Double, sessions: [RawAgentEventEntry]) {
        self.generatedAtUnixSeconds = generatedAtUnixSeconds
        self.sessions = sessions
    }
}

public enum RawAgentEventFeedSample: Equatable, Codable, Sendable {
    case loaded(RawAgentEventFeed)
    case missing
    case permissionDenied(String)
    case invalid(String)
}

public struct CodingAgentRow: Equatable, Codable, Sendable {
    public var key: ProcessKey
    public var agent: CodingAgentKind
    public var worktree: String
    public var state: CodingAgentActivityState
    public var cpuPercent: Double
    public var footprintBytes: UInt64
    public var awakeAgeSeconds: Double
    public var instanceCount: Int
    public var source: CodingAgentSignalSource
    public var hookToolName: String?
    public var hookSummary: String?
    public var sessionId: String?
    public var worktreePath: String?

    public var displayAgent: String {
        instanceCount > 1 ? "\(agent.displayName) x\(instanceCount)" : agent.displayName
    }

    public var displayPillLabel: String {
        if source == .hook && state == .running {
            return "TOOL"
        }
        return state.pillLabel
    }

    public init(
        key: ProcessKey, agent: CodingAgentKind, worktree: String, state: CodingAgentActivityState,
        cpuPercent: Double, footprintBytes: UInt64, awakeAgeSeconds: Double = 0, instanceCount: Int = 1,
        source: CodingAgentSignalSource = .heuristic,
        hookToolName: String? = nil,
        hookSummary: String? = nil,
        sessionId: String? = nil,
        worktreePath: String? = nil
    ) {
        self.key = key; self.agent = agent; self.worktree = worktree; self.state = state
        self.cpuPercent = cpuPercent; self.footprintBytes = footprintBytes
        self.awakeAgeSeconds = awakeAgeSeconds; self.instanceCount = max(1, instanceCount)
        self.source = source
        self.hookToolName = hookToolName
        self.hookSummary = hookSummary
        self.sessionId = sessionId
        self.worktreePath = worktreePath
    }

    private enum CodingKeys: String, CodingKey {
        case key, agent, worktree, state, cpuPercent, footprintBytes, awakeAgeSeconds, instanceCount
        case source, hookToolName, hookSummary, sessionId, worktreePath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.key = try c.decode(ProcessKey.self, forKey: .key)
        self.agent = try c.decode(CodingAgentKind.self, forKey: .agent)
        self.worktree = try c.decode(String.self, forKey: .worktree)
        self.state = try c.decode(CodingAgentActivityState.self, forKey: .state)
        self.cpuPercent = try c.decode(Double.self, forKey: .cpuPercent)
        self.footprintBytes = try c.decode(UInt64.self, forKey: .footprintBytes)
        self.awakeAgeSeconds = try c.decodeIfPresent(Double.self, forKey: .awakeAgeSeconds) ?? 0
        self.instanceCount = max(1, try c.decodeIfPresent(Int.self, forKey: .instanceCount) ?? 1)
        self.source = try c.decodeIfPresent(CodingAgentSignalSource.self, forKey: .source) ?? .heuristic
        self.hookToolName = try c.decodeIfPresent(String.self, forKey: .hookToolName)
        self.hookSummary = try c.decodeIfPresent(String.self, forKey: .hookSummary)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        self.worktreePath = try c.decodeIfPresent(String.self, forKey: .worktreePath)
    }
}

public struct CodingAgentSnapshot: Equatable, Codable, Sendable {
    public var agents: [CodingAgentRow]
    public var totalAgentCount: Int
    public var fleetState: CodingAgentFleetState
    public var activeCount: Int
    public var waitingCount: Int
    public var stalledCount: Int
    public var approvalCount: Int
    public var errorCount: Int
    public var hookVerifiedCount: Int
    public var totalBusyCores: Double
    public var totalFootprintBytes: UInt64
    public var feedFreshness: SampleFreshness
    public var status: DomainStatus

    public init(
        agents: [CodingAgentRow] = [],
        totalAgentCount: Int? = nil,
        fleetState: CodingAgentFleetState = .unavailable,
        activeCount: Int = 0,
        waitingCount: Int = 0,
        stalledCount: Int = 0,
        approvalCount: Int = 0,
        errorCount: Int = 0,
        hookVerifiedCount: Int = 0,
        totalBusyCores: Double = 0,
        totalFootprintBytes: UInt64 = 0,
        feedFreshness: SampleFreshness = .unavailable,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.agents = agents; self.totalAgentCount = totalAgentCount ?? agents.count
        self.fleetState = fleetState
        self.activeCount = activeCount; self.waitingCount = waitingCount; self.stalledCount = stalledCount
        self.approvalCount = approvalCount; self.errorCount = errorCount; self.hookVerifiedCount = hookVerifiedCount
        self.totalBusyCores = totalBusyCores; self.totalFootprintBytes = totalFootprintBytes
        self.feedFreshness = feedFreshness
        self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case agents, totalAgentCount, fleetState, activeCount, waitingCount, stalledCount
        case approvalCount, errorCount, hookVerifiedCount
        case totalBusyCores, totalFootprintBytes, feedFreshness, status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let agents = try c.decode([CodingAgentRow].self, forKey: .agents)
        self.agents = agents
        self.totalAgentCount = try c.decodeIfPresent(Int.self, forKey: .totalAgentCount) ?? agents.count
        self.fleetState = try c.decode(CodingAgentFleetState.self, forKey: .fleetState)
        self.activeCount = try c.decodeIfPresent(Int.self, forKey: .activeCount) ?? 0
        self.waitingCount = try c.decodeIfPresent(Int.self, forKey: .waitingCount) ?? 0
        self.stalledCount = try c.decodeIfPresent(Int.self, forKey: .stalledCount) ?? 0
        self.approvalCount = try c.decodeIfPresent(Int.self, forKey: .approvalCount) ?? 0
        self.errorCount = try c.decodeIfPresent(Int.self, forKey: .errorCount) ?? 0
        self.hookVerifiedCount = try c.decodeIfPresent(Int.self, forKey: .hookVerifiedCount) ?? 0
        self.totalBusyCores = try c.decodeIfPresent(Double.self, forKey: .totalBusyCores) ?? 0
        self.totalFootprintBytes = try c.decodeIfPresent(UInt64.self, forKey: .totalFootprintBytes) ?? 0
        self.feedFreshness = try c.decodeIfPresent(SampleFreshness.self, forKey: .feedFreshness) ?? .unavailable
        self.status = try c.decode(DomainStatus.self, forKey: .status)
    }
}

public enum CodingAgentProbeLogic {
    public static let waitingWindowSeconds = 120.0
    public static let activeCpuThresholdPercent = 3.0
    public static let busyChildCpuThresholdPercent = 5.0
    public static let defaultHookTTLSeconds = 600.0
    public static let minHookTTLSeconds = 10.0
    public static let maxHookTTLSeconds = 86_400.0
    public static let maxFutureSkewSeconds = 300.0
    public static let maxHookSessions = 32
    public static let stalledHookOverrideFreshnessSeconds = 60.0
    public static let inputHookActiveOverrideAgeSeconds = 15.0

    public static func sanitize(_ text: String, maxLength: Int = 48) -> String {
        let stripped = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? UnicodeScalar(32)! : scalar
        }))
        let collapsed = stripped.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength))
    }

    public static func isScriptRuntime(processName: String) -> Bool {
        let lower = DevPulseProbeLogic.normalizeBinaryName(processName).lowercased()
        if ["node", "bun", "deno", "python", "python3"].contains(lower) {
            return true
        }
        return lower.hasPrefix("python3.")
    }

    public static func classifyDirect(processName: String, executablePath: String? = nil) -> CodingAgentKind? {
        // Exclude macOS GUI desktop apps (e.g. Claude.app, Codex.app) so only CLI coding agents match.
        if let path = executablePath, path.contains(".app/Contents/") {
            return nil
        }
        let normName = DevPulseProbeLogic.normalizeBinaryName(processName).lowercased()
        let normPathBase = executablePath.map { DevPulseProbeLogic.normalizeBinaryName(($0 as NSString).lastPathComponent).lowercased() } ?? ""
        for name in [normName, normPathBase] where !name.isEmpty {
            switch name {
            case "agy", "antigravity": return .agy
            case "claude": return .claude
            case "codex": return .codex
            case "pi": return .pi
            case "opencode": return .opencode
            case "aider": return .aider
            case "cursor-agent": return .cursorAgent
            default: break
            }
        }
        return nil
    }

    /// Classifies script-wrapped coding agents using ONLY bounded `argv` tokens (never `envp`).
    /// Also checks `argv[0]` basename in case a Node/Python runtime rewrote `process.title`.
    public static func classifyWrapped(argvPrefix: [String]) -> CodingAgentKind? {
        guard !argvPrefix.isEmpty else { return nil }
        let arg0Base = (argvPrefix[0] as NSString).lastPathComponent
        if let renamed = classifyDirect(processName: arg0Base) {
            return renamed
        }
        guard argvPrefix.count >= 2 else { return nil }
        for arg in argvPrefix.dropFirst().prefix(3) {
            if arg.hasPrefix("-") { continue }
            let lower = arg.lowercased()
            let base = (lower as NSString).lastPathComponent
            if base == "claude" || base == "claude.js" || base == "claude-code"
                || lower.contains("node_modules/@anthropic-ai/claude-code/") {
                return .claude
            }
            if base == "codex" || base == "codex.js"
                || lower.contains("node_modules/@openai/codex/") {
                return .codex
            }
            if base == "pi" || base == "pi.js"
                || lower.contains("node_modules/@mariozechner/pi-coding-agent/") {
                return .pi
            }
            if base == "opencode" || base == "opencode.js"
                || lower.contains("node_modules/opencode-ai/") {
                return .opencode
            }
            if base == "aider" || base == "aider.py" {
                return .aider
            }
            if base == "agy" || base == "antigravity"
                || lower.contains("/antigravity-cli/") {
                return .agy
            }
            if base == "cursor-agent" || base == "cursor-agent.js" {
                return .cursorAgent
            }
            // Only inspect the first non-flag script/subcommand argument so user arguments are never misclassified.
            break
        }
        return nil
    }

    /// Extracts a compact, zero-filesystem worktree label purely from the kernel-reported `cwd` string.
    public static func worktreeLabel(from rawPath: String?) -> String {
        guard let rawPath, !rawPath.isEmpty else { return "--" }
        let cleaned = sanitize(rawPath, maxLength: 512)
        guard !cleaned.isEmpty else { return "--" }
        let parts = cleaned.split(separator: "/").map(String.init)
        guard let last = parts.last, !last.isEmpty else { return "/" }
        // Show parent/leaf for nested worktree folders (e.g. "app/wt-auth"), otherwise just the repo folder name.
        if parts.count >= 2 {
            let parent = parts[parts.count - 2]
            let lowerLast = last.lowercased()
            let lowerParent = parent.lowercased()
            if lowerLast.hasPrefix("wt-") || lowerLast.contains("worktree")
                || lowerParent == "workspaces" || lowerParent == "worktrees"
                || lowerParent.hasSuffix(".clove") {
                return sanitize("\(parent)/\(last)", maxLength: 32)
            }
            // Avoid leaking just "Users" for home directory root
            if parent == "Users" && parts.count == 2 {
                return "~"
            }
        }
        return sanitize(last, maxLength: 32)
    }

    /// Parses strictly up to `min(argc, maxArgs)` non-empty arguments from a `KERN_PROCARGS2` buffer.
    /// Uses XNU's exact pointer-size alignment boundary after `exec_path` so an empty `argv[0]`
    /// (even with a short NUL run) or zero-filled `argv` entry can never advance decoding into `envp`.
    public static func parseArgvPrefix(from bytes: [UInt8], count: Int? = nil, maxArgs: Int = 4) -> [String] {
        let validCount = min(bytes.count, count ?? bytes.count)
        guard maxArgs > 0, validCount >= 4 else { return [] }
        let argc: Int32 = bytes.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 0, as: Int32.self)
        }
        guard argc > 0, argc <= 4096 else { return [] }
        let limit = min(Int(argc), maxArgs)
        var execEnd = 4
        while execEnd < validCount && bytes[execEnd] != 0 { execEnd += 1 }
        guard execEnd > 4, execEnd < validCount else { return [] }

        // XNU pads exec_path + its NUL terminator to a pointer-size boundary relative to offset 4.
        let ptrSize = MemoryLayout<UnsafeRawPointer>.size
        let execWithNul = (execEnd - 4) + 1
        let alignedArgv0 = 4 + ((execWithNul + ptrSize - 1) & ~(ptrSize - 1))
        guard alignedArgv0 < validCount else { return [] }
        for padIdx in execEnd..<alignedArgv0 {
            if bytes[padIdx] != 0 { return [] }
        }
        // An empty argv[0] at the exact aligned boundary is ambiguous with envp; reject safely.
        guard bytes[alignedArgv0] != 0 else { return [] }

        var idx = alignedArgv0
        var args: [String] = []
        args.reserveCapacity(limit)
        while args.count < limit && idx < validCount {
            let start = idx
            while idx < validCount && bytes[idx] != 0 { idx += 1 }
            // Stop on empty/zero-filled argv entry so decoding never drifts past argv into envp.
            if idx == start { break }
            let token = String(decoding: bytes[start..<idx], as: UTF8.self)
            args.append(token)
            if idx < validCount { idx += 1 } // advance past NUL terminator of this argv entry
        }
        return args
    }

    /// Collapses duplicate `(agent, fullCwd)` processes into a single scannable row
    /// while preserving highest severity state and summed CPU, footprint, and instance counts.
    /// Processes whose `rawCwd` is unknown (`nil`/empty) stay separate per PID so unrelated sessions never merge.
    public static func groupAgentRows(_ entries: [(row: CodingAgentRow, rawCwd: String?)]) -> [CodingAgentRow] {
        struct GroupKey: Hashable {
            let agent: CodingAgentKind
            let cwdKey: String
        }
        struct Accum {
            var repKey: ProcessKey
            var repSeverity: Int
            var repIsHook: Bool
            var repCpu: Double
            var repMem: UInt64
            var worktree: String
            var worktreePath: String?
            var state: CodingAgentActivityState
            var source: CodingAgentSignalSource
            var hookToolName: String?
            var hookSummary: String?
            var sessionId: String?
            var cpuSum: Double
            var memSum: UInt64
            var maxAwake: Double
            var instances: Int
        }
        var groups: [GroupKey: Accum] = [:]
        groups.reserveCapacity(entries.count)
        for entry in entries {
            let row = entry.row
            let cwdKey: String
            if let raw = entry.rawCwd, !raw.isEmpty {
                cwdKey = raw
            } else if let sid = row.sessionId, !sid.isEmpty, row.key.pid <= 0 {
                cwdKey = "\0sid:\(sid)"
            } else {
                cwdKey = "\0pid:\(row.key.pid):\(row.key.startAbstime)"
            }
            let gk = GroupKey(agent: row.agent, cwdKey: cwdKey)
            let count = max(1, row.instanceCount)
            let rowIsHook = (row.source == .hook)
            if var acc = groups[gk] {
                let isBetterRep =
                    row.state.severity > acc.repSeverity
                    || (row.state.severity == acc.repSeverity && rowIsHook && !acc.repIsHook)
                    || (row.state.severity == acc.repSeverity && rowIsHook == acc.repIsHook && row.cpuPercent > acc.repCpu)
                    || (row.state.severity == acc.repSeverity && rowIsHook == acc.repIsHook && row.cpuPercent == acc.repCpu && row.footprintBytes > acc.repMem)
                    || (row.state.severity == acc.repSeverity && rowIsHook == acc.repIsHook && row.cpuPercent == acc.repCpu && row.footprintBytes == acc.repMem && row.key.pid < acc.repKey.pid)
                if isBetterRep {
                    acc.repKey = row.key
                    acc.repSeverity = row.state.severity
                    acc.repIsHook = rowIsHook
                    acc.repCpu = row.cpuPercent
                    acc.repMem = row.footprintBytes
                    acc.worktree = row.worktree
                    acc.worktreePath = row.worktreePath ?? entry.rawCwd ?? acc.worktreePath
                    acc.state = row.state
                    acc.source = row.source
                    acc.hookToolName = row.hookToolName
                    acc.hookSummary = row.hookSummary
                    acc.sessionId = row.sessionId
                } else {
                    if acc.worktreePath == nil {
                        acc.worktreePath = row.worktreePath ?? entry.rawCwd
                    }
                }
                acc.cpuSum += row.cpuPercent
                acc.memSum &+= row.footprintBytes
                acc.maxAwake = max(acc.maxAwake, row.awakeAgeSeconds)
                acc.instances += count
                groups[gk] = acc
            } else {
                groups[gk] = Accum(
                    repKey: row.key,
                    repSeverity: row.state.severity,
                    repIsHook: rowIsHook,
                    repCpu: row.cpuPercent,
                    repMem: row.footprintBytes,
                    worktree: row.worktree,
                    worktreePath: row.worktreePath ?? entry.rawCwd,
                    state: row.state,
                    source: row.source,
                    hookToolName: row.hookToolName,
                    hookSummary: row.hookSummary,
                    sessionId: row.sessionId,
                    cpuSum: row.cpuPercent,
                    memSum: row.footprintBytes,
                    maxAwake: row.awakeAgeSeconds,
                    instances: count
                )
            }
        }
        var keyed: [(cwdKey: String, row: CodingAgentRow)] = groups.map { key, acc in
            (
                cwdKey: key.cwdKey,
                row: CodingAgentRow(
                    key: acc.repKey,
                    agent: key.agent,
                    worktree: acc.worktree,
                    state: acc.state,
                    cpuPercent: acc.cpuSum,
                    footprintBytes: acc.memSum,
                    awakeAgeSeconds: acc.maxAwake,
                    instanceCount: acc.instances,
                    source: acc.source,
                    hookToolName: acc.hookToolName,
                    hookSummary: acc.hookSummary,
                    sessionId: acc.sessionId,
                    worktreePath: acc.worktreePath
                )
            )
        }
        keyed.sort { a, b in
            if a.row.state.severity != b.row.state.severity { return a.row.state.severity > b.row.state.severity }
            if (a.row.source == .hook) != (b.row.source == .hook) { return a.row.source == .hook }
            if a.row.cpuPercent != b.row.cpuPercent { return a.row.cpuPercent > b.row.cpuPercent }
            if a.row.footprintBytes != b.row.footprintBytes { return a.row.footprintBytes > b.row.footprintBytes }
            if a.row.instanceCount != b.row.instanceCount { return a.row.instanceCount > b.row.instanceCount }
            if a.row.agent.rawValue != b.row.agent.rawValue { return a.row.agent.rawValue < b.row.agent.rawValue }
            if a.row.worktree != b.row.worktree { return a.row.worktree < b.row.worktree }
            if a.cwdKey != b.cwdKey { return a.cwdKey < b.cwdKey }
            return a.row.key.pid < b.row.key.pid
        }
        return keyed.map(\.row)
    }

    /// Convenience overload when full `cwd` paths are unavailable; keeps each PID separate (no cross-PID merging).
    public static func groupAgentRows(_ agents: [CodingAgentRow]) -> [CodingAgentRow] {
        groupAgentRows(agents.map { ($0, nil) })
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else {
            return nil
        }
        return n.doubleValue
    }

    private static func normalizePath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        let cleaned = sanitize(trimmed, maxLength: 512)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > 1 && cleaned.hasSuffix("/") {
            return String(cleaned.dropLast())
        }
        return cleaned
    }

    public static func parseAgentEventFeed(data: Data) -> Result<RawAgentEventFeed, FeedParseError> {
        guard data.count <= HardenedFeedReader.maxFeedBytes else {
            return .failure(FeedParseError("Agent event feed exceeds 64 KiB limit"))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(FeedParseError("Malformed agent event feed JSON"))
        }
        guard let root = rawObj as? [String: Any] else {
            return .failure(FeedParseError("Agent event feed root must be an object"))
        }
        guard let version = finiteDouble(root["schemaVersion"]), version == 1 else {
            return .failure(FeedParseError("Agent event feed schemaVersion must be 1"))
        }
        guard let generatedAt = finiteDouble(root["generatedAt"]), generatedAt > 0, generatedAt < 1e12 else {
            return .failure(FeedParseError("Agent event feed generatedAt must be a positive Unix timestamp"))
        }
        guard let rawSessions = root["sessions"] as? [[String: Any]] else {
            return .failure(FeedParseError("Agent event feed sessions must be an array"))
        }

        var sessions: [RawAgentEventEntry] = []
        sessions.reserveCapacity(min(rawSessions.count, maxHookSessions))
        var seenIDs = Set<String>()
        for item in rawSessions {
            if sessions.count >= maxHookSessions { break }
            guard let rawID = item["sessionId"] as? String else { continue }
            let sessionId = sanitize(rawID, maxLength: 48)
            guard !sessionId.isEmpty, seenIDs.insert(sessionId).inserted else { continue }
            guard let rawAgent = item["agent"] as? String,
                  let agent = CodingAgentKind.parse(rawAgent) else { continue }
            guard let rawState = item["state"] as? String,
                  let state = AgentHookEventState.parse(rawState) else { continue }
            guard let updatedAt = finiteDouble(item["updatedAt"]), updatedAt > 0, updatedAt < 1e12 else { continue }
            let ttlRaw = finiteDouble(item["ttlSeconds"]) ?? defaultHookTTLSeconds
            let ttl = min(maxHookTTLSeconds, max(minHookTTLSeconds, ttlRaw))
            let pid: Int32? = finiteDouble(item["pid"]).flatMap {
                ($0 >= 2 && $0 <= Double(Int32.max)) ? Int32($0.rounded()) : nil
            }
            let startAbstime: UInt64? = finiteDouble(item["startAbstime"]).flatMap {
                ($0 > 0 && $0 < Double(UInt64.max)) ? UInt64($0.rounded()) : nil
            }
            let worktree = normalizePath(item["worktree"] as? String)
            let toolName = (item["toolName"] as? String)
                .map { sanitize($0, maxLength: 24) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let summary = (item["summary"] as? String)
                .map { sanitize($0, maxLength: 64) }
                .flatMap { $0.isEmpty ? nil : $0 }
            sessions.append(RawAgentEventEntry(
                sessionId: sessionId,
                agent: agent,
                pid: pid,
                startAbstime: startAbstime,
                worktree: worktree,
                state: state,
                toolName: toolName,
                summary: summary,
                updatedAtUnixSeconds: updatedAt,
                ttlSeconds: ttl
            ))
        }
        return .success(RawAgentEventFeed(generatedAtUnixSeconds: generatedAt, sessions: sessions))
    }

    public static func evaluateAgentEventFeed(
        sample: RawAgentEventFeedSample?,
        wallUnixSeconds: Double?
    ) -> (sessions: [RawAgentEventEntry], freshness: SampleFreshness) {
        guard let sample else { return ([], .unavailable) }
        switch sample {
        case .missing, .invalid:
            return ([], .unavailable)
        case .permissionDenied:
            return ([], .permissionDenied)
        case .loaded(let feed):
            if let wall = wallUnixSeconds, wall.isFinite {
                if wall - feed.generatedAtUnixSeconds < -maxFutureSkewSeconds {
                    return ([], .stale)
                }
            }
            var fresh: [RawAgentEventEntry] = []
            var sawAnyActive = false
            for entry in feed.sessions {
                if entry.state == .done { continue }
                sawAnyActive = true
                if let wall = wallUnixSeconds, wall.isFinite {
                    let age = wall - entry.updatedAtUnixSeconds
                    if age < -maxFutureSkewSeconds || age > entry.ttlSeconds {
                        continue
                    }
                }
                fresh.append(entry)
            }
            if fresh.isEmpty {
                return ([], sawAnyActive ? .stale : .live)
            }
            return (fresh, .live)
        }
    }

    /// Keep session identity before process grouping and the display row limit are applied.
    public static func notableHookStates(
        sample: RawAgentEventFeedSample?, wallUnixSeconds: Double?
    ) -> [String: AgentHookEventState] {
        let events = evaluateAgentEventFeed(sample: sample, wallUnixSeconds: wallUnixSeconds)
        var states: [String: AgentHookEventState] = [:]
        for event in events.sessions {
            switch event.state {
            case .waitingApproval, .waitingInput, .error: states[event.sessionId] = event.state
            case .thinking, .tool, .idle, .done: break
            }
        }
        return states
    }

    /// Merges fresh Tier-2 hook events into Tier-1 process entries without losing CPU/footprint telemetry
    /// or creating ghost rows for exited or recycled local PIDs.
    public static func mergeHookEvents(
        entries: [(row: CodingAgentRow, rawCwd: String?)],
        hookSessions: [RawAgentEventEntry],
        wallUnixSeconds: Double?,
        liveProcessStartTimes: [Int32: UInt64]? = nil
    ) -> [(row: CodingAgentRow, rawCwd: String?)] {
        guard !hookSessions.isEmpty else { return entries }
        var merged = entries
        let originalCount = entries.count
        var claimedIndices = Set<Int>()

        // Apply highest severity / most recently updated hook events first for deterministic claiming.
        let orderedHooks = hookSessions.sorted { a, b in
            let sa = a.state.activityState?.severity ?? -1
            let sb = b.state.activityState?.severity ?? -1
            if sa != sb { return sa > sb }
            if a.updatedAtUnixSeconds != b.updatedAtUnixSeconds { return a.updatedAtUnixSeconds > b.updatedAtUnixSeconds }
            return a.sessionId < b.sessionId
        }

        func canApply(_ hook: RawAgentEventEntry, to row: CodingAgentRow) -> Bool {
            let age = wallUnixSeconds.map { $0 - hook.updatedAtUnixSeconds } ?? 0
            // A new turn can begin without a start hook. An old turn-complete event
            // must not win over either live CPU activity or a fresh tool event.
            if hook.state == .waitingInput && (row.state == .active || row.state == .running) {
                return age <= inputHookActiveOverrideAgeSeconds
            }
            if row.state == .stalled && hook.state != .waitingApproval && hook.state != .error {
                return age <= stalledHookOverrideFreshnessSeconds
            }
            return true
        }

        func applyHook(_ hook: RawAgentEventEntry, to index: Int) {
            var row = merged[index].row
            // The path belongs to the same session as the status and tool name.
            guard let activity = hook.state.activityState, canApply(hook, to: row) else { return }
            claimedIndices.insert(index)
            row.state = activity
            row.source = .hook
            row.hookToolName = hook.toolName
            row.hookSummary = hook.summary
            row.sessionId = hook.sessionId
            if let path = hook.worktree {
                if row.worktree == "--" || row.worktree.isEmpty { row.worktree = worktreeLabel(from: path) }
                if row.worktreePath == nil { row.worktreePath = path }
                if merged[index].rawCwd == nil { merged[index].rawCwd = path }
            }
            merged[index].row = row
        }

        // Pass 1: Reserve exact PID (+ optional startAbstime) matches strictly against original Tier-1 rows
        // before worktree matching runs, so a PID-less hook cannot steal a PID-bound row and a lower-severity
        // PID hook cannot overwrite a row already claimed by a higher-severity hook.
        var reservedIndices = Set<Int>()
        var remainingHooks: [RawAgentEventEntry] = []
        remainingHooks.reserveCapacity(orderedHooks.count)
        for hook in orderedHooks {
            guard hook.state.activityState != nil else { continue }
            guard let hookPid = hook.pid else {
                remainingHooks.append(hook)
                continue
            }
            if let matchIdx = (0..<originalCount).first(where: { merged[$0].row.key.pid == hookPid }) {
                let r = merged[matchIdx].row
                guard r.agent == hook.agent else { continue }
                if let expectedStart = hook.startAbstime, expectedStart > 0, r.key.startAbstime > 0,
                   r.key.startAbstime != expectedStart {
                    // PID was recycled by a different process; reject before worktree or synthetic fallback.
                    continue
                }
                reservedIndices.insert(matchIdx)
                if !claimedIndices.contains(matchIdx) {
                    applyHook(hook, to: matchIdx)
                }
                continue
            }
            // If we have a complete live PID table, verify both liveness and startAbstime match.
            if let liveProcessStartTimes {
                guard let liveStart = liveProcessStartTimes[hookPid] else {
                    continue
                }
                if let expectedStart = hook.startAbstime, expectedStart > 0, liveStart > 0,
                   liveStart != expectedStart {
                    continue
                }
            }
            remainingHooks.append(hook)
        }

        // Pass 2: Match remaining hooks by (agent, normalized worktree path) against unclaimed original rows,
        // or append an honest synthetic hook-backed row.
        for hook in remainingHooks {
            guard let hookActivity = hook.state.activityState else { continue }
            let normHookCwd = normalizePath(hook.worktree)
            if let normHookCwd {
                let candidates = (0..<originalCount).filter { idx in
                    guard !reservedIndices.contains(idx), !claimedIndices.contains(idx) else { return false }
                    let row = merged[idx].row
                    return row.agent == hook.agent && normalizePath(merged[idx].rawCwd ?? row.worktreePath) == normHookCwd
                }
                if let match = candidates.first(where: { canApply(hook, to: merged[$0].row) }) ?? candidates.first {
                    applyHook(hook, to: match)
                    continue
                }
            }

            let pid = hook.pid ?? 0
            let startAbs = hook.startAbstime ?? 0
            let wtLabel = worktreeLabel(from: normHookCwd)
            let synthRow = CodingAgentRow(
                key: ProcessKey(pid: pid, startAbstime: startAbs),
                agent: hook.agent,
                worktree: wtLabel,
                state: hookActivity,
                cpuPercent: 0,
                footprintBytes: 0,
                awakeAgeSeconds: 0,
                instanceCount: 1,
                source: .hook,
                hookToolName: hook.toolName,
                hookSummary: hook.summary,
                sessionId: hook.sessionId,
                worktreePath: normHookCwd
            )
            merged.append((row: synthRow, rawCwd: normHookCwd))
        }
        return merged
    }

    public static func summarizeFleet(
        entries: [(row: CodingAgentRow, rawCwd: String?)],
        displayLimit: Int = 16,
        processStatus: DomainStatus,
        isBaseline: Bool,
        hookFeedSample: RawAgentEventFeedSample? = nil,
        wallUnixSeconds: Double? = nil,
        liveProcessStartTimes: [Int32: UInt64]? = nil
    ) -> CodingAgentSnapshot {
        let evalFeed = evaluateAgentEventFeed(sample: hookFeedSample, wallUnixSeconds: wallUnixSeconds)
        let processEnumerated = (processStatus.freshness != .permissionDenied && processStatus.freshness != .unavailable)
        let isBaselineSample = isBaseline || processStatus.freshness == .baseline

        if !processEnumerated && evalFeed.sessions.isEmpty {
            return CodingAgentSnapshot(
                agents: [], fleetState: .unavailable,
                feedFreshness: evalFeed.freshness, status: processStatus
            )
        }
        if isBaselineSample && evalFeed.sessions.isEmpty {
            return CodingAgentSnapshot(
                agents: [], fleetState: .sampling,
                feedFreshness: evalFeed.freshness, status: processStatus
            )
        }

        // Preserve enumerated Tier-1 process identities and live PID start times even on baseline ticks
        // so exited/recycled PIDs in agent-events.json can never resurrect as ghost rows and live
        // agents do not vanish during baseline/occluded-sentinel samples.
        let combinedEntries = mergeHookEvents(
            entries: processEnumerated ? entries : [],
            hookSessions: evalFeed.sessions,
            wallUnixSeconds: wallUnixSeconds,
            liveProcessStartTimes: processEnumerated ? liveProcessStartTimes : nil
        )
        var totalCount = 0
        var active = 0
        var waiting = 0
        var stalled = 0
        var approval = 0
        var errorCount = 0
        var hookVerified = 0
        var cpuSum = 0.0
        var memSum: UInt64 = 0
        for entry in combinedEntries {
            let row = entry.row
            let count = max(1, row.instanceCount)
            totalCount += count
            if row.source == .hook { hookVerified += count }
            switch row.state {
            case .approval: approval += count
            case .error: errorCount += count
            case .stalled: stalled += count
            case .active, .running: active += count
            case .waiting, .input: waiting += count
            case .idle: break
            }
            cpuSum += row.cpuPercent
            memSum &+= row.footprintBytes
        }

        // If all hook sessions were filtered out (e.g. exited PIDs) during a baseline tick,
        // keep reporting `.sampling` rather than emitting zero-CPU heuristic rows prematurely.
        if isBaselineSample && hookVerified == 0 {
            return CodingAgentSnapshot(
                agents: [], fleetState: .sampling,
                feedFreshness: evalFeed.freshness, status: processStatus
            )
        }

        let fleetState: CodingAgentFleetState
        if approval > 0 {
            fleetState = .approval
        } else if errorCount > 0 {
            fleetState = .error
        } else if stalled > 0 {
            fleetState = .stalled
        } else if active > 0 {
            fleetState = .active
        } else if waiting > 0 {
            fleetState = .waiting
        } else if totalCount > 0 {
            fleetState = .idle
        } else {
            fleetState = .clear
        }
        let grouped = groupAgentRows(combinedEntries)
        let effectiveStatus: DomainStatus
        if (!processEnumerated || isBaselineSample) && !grouped.isEmpty {
            effectiveStatus = DomainStatus(freshness: .live, updatedMonotonicNs: processStatus.updatedMonotonicNs, coverage: processStatus.coverage)
        } else {
            effectiveStatus = processStatus
        }
        return CodingAgentSnapshot(
            agents: Array(grouped.prefix(max(0, displayLimit))),
            totalAgentCount: totalCount,
            fleetState: fleetState,
            activeCount: active,
            waitingCount: waiting,
            stalledCount: stalled,
            approvalCount: approval,
            errorCount: errorCount,
            hookVerifiedCount: hookVerified,
            totalBusyCores: cpuSum / 100.0,
            totalFootprintBytes: memSum,
            feedFreshness: evalFeed.freshness,
            status: effectiveStatus
        )
    }

    /// Convenience overload when full `cwd` paths are unavailable; keeps each PID separate (no cross-PID merging).
    public static func summarizeFleet(
        agents: [CodingAgentRow],
        displayLimit: Int = 16,
        processStatus: DomainStatus,
        isBaseline: Bool
    ) -> CodingAgentSnapshot {
        summarizeFleet(
            entries: agents.map { ($0, nil) },
            displayLimit: displayLimit,
            processStatus: processStatus,
            isBaseline: isBaseline
        )
    }
}

public final class DarwinAgentEventFeedProbe {
    public static let feedFilename = "agent-events.json"
    private let directoryPath: String
    private let lock = NSLock()
    private var cachedFingerprint: FeedFileFingerprint?
    private var cachedSample: RawAgentEventFeedSample?

    public init(directoryURL: URL = HardenedFeedReader.defaultFeedsDirectory()) {
        self.directoryPath = directoryURL.path
    }

    public func readRawAgentEventFeed() -> RawAgentEventFeedSample {
        lock.lock()
        let prevFp = cachedFingerprint
        let prevSample = cachedSample
        lock.unlock()

        switch HardenedFeedReader.read(directoryPath: directoryPath, filename: Self.feedFilename, previousFingerprint: prevFp) {
        case .unchanged:
            if let prevSample { return prevSample }
            return readFresh()
        case .data(let data, let fp):
            let parsed: RawAgentEventFeedSample
            switch CodingAgentProbeLogic.parseAgentEventFeed(data: data) {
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
            clearCache(); return .invalid("Agent event feed exceeds 64 KiB limit")
        case .ioError(let code):
            clearCache(); return .invalid("Agent event read error (\(code))")
        }
    }

    private func clearCache() {
        lock.lock(); cachedFingerprint = nil; cachedSample = nil; lock.unlock()
    }

    private func readFresh() -> RawAgentEventFeedSample {
        clearCache()
        switch HardenedFeedReader.read(directoryPath: directoryPath, filename: Self.feedFilename, previousFingerprint: nil) {
        case .data(let data, let fp):
            let parsed: RawAgentEventFeedSample
            switch CodingAgentProbeLogic.parseAgentEventFeed(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock(); cachedFingerprint = fp; cachedSample = parsed; lock.unlock()
            return parsed
        case .unchanged, .missing: return .missing
        case .permissionDenied(let reason): return .permissionDenied(reason)
        case .tooLarge: return .invalid("Agent event feed exceeds 64 KiB limit")
        case .ioError(let code): return .invalid("Agent event read error (\(code))")
        }
    }
}
