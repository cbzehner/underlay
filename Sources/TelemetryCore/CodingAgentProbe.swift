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
}

public enum CodingAgentActivityState: String, Equatable, Codable, Sendable {
    case active, running, waiting, idle, stalled

    public var pillLabel: String {
        switch self {
        case .active: return "THINKING"
        case .running: return "RUNNING"
        case .waiting: return "WAITING"
        case .idle: return "IDLE"
        case .stalled: return "STALLED"
        }
    }

    public var severity: Int {
        switch self {
        case .stalled: return 4
        case .running: return 3
        case .active: return 2
        case .waiting: return 1
        case .idle: return 0
        }
    }
}

public enum CodingAgentFleetState: Int, Equatable, Codable, Sendable {
    case clear = 0, idle = 1, waiting = 2, active = 3, stalled = 4, sampling = 5, unavailable = 6

    public var label: String {
        switch self {
        case .clear: return "Clear"
        case .idle: return "Idle"
        case .waiting: return "Waiting"
        case .active: return "Active"
        case .stalled: return "Stalled"
        case .sampling: return "Sampling"
        case .unavailable: return "Unavailable"
        }
    }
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

    public var displayAgent: String {
        instanceCount > 1 ? "\(agent.displayName) x\(instanceCount)" : agent.displayName
    }

    public init(
        key: ProcessKey, agent: CodingAgentKind, worktree: String, state: CodingAgentActivityState,
        cpuPercent: Double, footprintBytes: UInt64, awakeAgeSeconds: Double = 0, instanceCount: Int = 1
    ) {
        self.key = key; self.agent = agent; self.worktree = worktree; self.state = state
        self.cpuPercent = cpuPercent; self.footprintBytes = footprintBytes
        self.awakeAgeSeconds = awakeAgeSeconds; self.instanceCount = max(1, instanceCount)
    }
}

public struct CodingAgentSnapshot: Equatable, Codable, Sendable {
    public var agents: [CodingAgentRow]
    public var totalAgentCount: Int
    public var fleetState: CodingAgentFleetState
    public var activeCount: Int
    public var waitingCount: Int
    public var stalledCount: Int
    public var totalBusyCores: Double
    public var totalFootprintBytes: UInt64
    public var status: DomainStatus

    public init(
        agents: [CodingAgentRow] = [],
        totalAgentCount: Int? = nil,
        fleetState: CodingAgentFleetState = .unavailable,
        activeCount: Int = 0,
        waitingCount: Int = 0,
        stalledCount: Int = 0,
        totalBusyCores: Double = 0,
        totalFootprintBytes: UInt64 = 0,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.agents = agents; self.totalAgentCount = totalAgentCount ?? agents.count
        self.fleetState = fleetState
        self.activeCount = activeCount; self.waitingCount = waitingCount; self.stalledCount = stalledCount
        self.totalBusyCores = totalBusyCores; self.totalFootprintBytes = totalFootprintBytes
        self.status = status
    }
}

public enum CodingAgentProbeLogic {
    public static let waitingWindowSeconds = 120.0
    public static let activeCpuThresholdPercent = 3.0
    public static let busyChildCpuThresholdPercent = 5.0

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
            var repCpu: Double
            var repMem: UInt64
            var worktree: String
            var state: CodingAgentActivityState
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
            } else {
                cwdKey = "\0pid:\(row.key.pid):\(row.key.startAbstime)"
            }
            let gk = GroupKey(agent: row.agent, cwdKey: cwdKey)
            let count = max(1, row.instanceCount)
            if var acc = groups[gk] {
                let isBetterRep =
                    row.state.severity > acc.repSeverity
                    || (row.state.severity == acc.repSeverity && row.cpuPercent > acc.repCpu)
                    || (row.state.severity == acc.repSeverity && row.cpuPercent == acc.repCpu && row.footprintBytes > acc.repMem)
                    || (row.state.severity == acc.repSeverity && row.cpuPercent == acc.repCpu && row.footprintBytes == acc.repMem && row.key.pid < acc.repKey.pid)
                if isBetterRep {
                    acc.repKey = row.key
                    acc.repSeverity = row.state.severity
                    acc.repCpu = row.cpuPercent
                    acc.repMem = row.footprintBytes
                    acc.worktree = row.worktree
                }
                if row.state.severity > acc.state.severity {
                    acc.state = row.state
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
                    repCpu: row.cpuPercent,
                    repMem: row.footprintBytes,
                    worktree: row.worktree,
                    state: row.state,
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
                    instanceCount: acc.instances
                )
            )
        }
        keyed.sort { a, b in
            if a.row.state.severity != b.row.state.severity { return a.row.state.severity > b.row.state.severity }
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

    public static func summarizeFleet(
        entries: [(row: CodingAgentRow, rawCwd: String?)],
        displayLimit: Int = 16,
        processStatus: DomainStatus,
        isBaseline: Bool
    ) -> CodingAgentSnapshot {
        if processStatus.freshness == .permissionDenied || processStatus.freshness == .unavailable {
            return CodingAgentSnapshot(agents: [], fleetState: .unavailable, status: processStatus)
        }
        if isBaseline || processStatus.freshness == .baseline {
            return CodingAgentSnapshot(agents: [], fleetState: .sampling, status: processStatus)
        }
        var totalCount = 0
        var active = 0
        var waiting = 0
        var stalled = 0
        var cpuSum = 0.0
        var memSum: UInt64 = 0
        for entry in entries {
            let row = entry.row
            let count = max(1, row.instanceCount)
            totalCount += count
            switch row.state {
            case .stalled: stalled += count
            case .active, .running: active += count
            case .waiting: waiting += count
            case .idle: break
            }
            cpuSum += row.cpuPercent
            memSum &+= row.footprintBytes
        }
        let fleetState: CodingAgentFleetState
        if stalled > 0 {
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
        let grouped = groupAgentRows(entries)
        return CodingAgentSnapshot(
            agents: Array(grouped.prefix(max(0, displayLimit))),
            totalAgentCount: totalCount,
            fleetState: fleetState,
            activeCount: active,
            waitingCount: waiting,
            stalledCount: stalled,
            totalBusyCores: cpuSum / 100.0,
            totalFootprintBytes: memSum,
            status: processStatus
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
