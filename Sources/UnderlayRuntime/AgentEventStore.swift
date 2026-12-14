import Darwin
import Foundation
import TelemetryCore

public struct AgentEventStoreError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Hardened, concurrency-safe local store for `~/.config/underlay/feeds/agent-events.json`.
/// Uses `0700` feed directory, `O_NOFOLLOW` descriptor-relative I/O, advisory `flock(LOCK_EX)`
/// across concurrent agent hooks, `0600` atomic temp-file + `renameat`, and strict 64 KiB cap.
public enum AgentEventStore {
    public static let feedFilename = DarwinAgentEventFeedProbe.feedFilename
    private static let lockFilename = ".agent-events.lock"

    @discardableResult
    public static func record(
        entry: RawAgentEventEntry,
        feedsDirectory: URL,
        nowUnixSeconds: Double = Date().timeIntervalSince1970
    ) throws -> RawAgentEventFeed {
        try withLockedFeedDirectory(feedsDirectory) { dirFd in
            var existingSessions: [RawAgentEventEntry] = []
            switch HardenedFeedReader.read(directoryPath: feedsDirectory.path, filename: feedFilename) {
            case .data(let data, _):
                if case .success(let feed) = CodingAgentProbeLogic.parseAgentEventFeed(data: data) {
                    existingSessions = feed.sessions
                }
            case .missing:
                existingSessions = []
            case .permissionDenied(let reason):
                throw AgentEventStoreError(reason)
            case .tooLarge, .ioError, .unchanged:
                existingSessions = []
            }

            let sanitizedID = CodingAgentProbeLogic.sanitize(entry.sessionId, maxLength: 48)
            guard !sanitizedID.isEmpty else {
                throw AgentEventStoreError("sessionId must not be empty")
            }

            // Prune expired or done sessions, and drop any previous entry for this sessionId.
            var nextSessions = existingSessions.filter { existing in
                guard existing.sessionId != sanitizedID, existing.state != .done else { return false }
                let age = nowUnixSeconds - existing.updatedAtUnixSeconds
                return age >= -CodingAgentProbeLogic.maxFutureSkewSeconds && age <= existing.ttlSeconds
            }

            if entry.state != .done {
                let normalized = RawAgentEventEntry(
                    sessionId: sanitizedID,
                    agent: entry.agent,
                    pid: entry.pid.flatMap { $0 >= 2 ? $0 : nil },
                    startAbstime: entry.startAbstime.flatMap { $0 > 0 ? $0 : nil },
                    worktree: entry.worktree.map { CodingAgentProbeLogic.sanitize($0, maxLength: 512) }.flatMap { $0.isEmpty ? nil : $0 },
                    state: entry.state,
                    toolName: entry.toolName.map { CodingAgentProbeLogic.sanitize($0, maxLength: 24) }.flatMap { $0.isEmpty ? nil : $0 },
                    summary: entry.summary.map { CodingAgentProbeLogic.sanitize($0, maxLength: 64) }.flatMap { $0.isEmpty ? nil : $0 },
                    updatedAtUnixSeconds: nowUnixSeconds,
                    ttlSeconds: min(CodingAgentProbeLogic.maxHookTTLSeconds, max(CodingAgentProbeLogic.minHookTTLSeconds, entry.ttlSeconds))
                )
                nextSessions.append(normalized)
            }

            nextSessions.sort { a, b in
                if a.updatedAtUnixSeconds != b.updatedAtUnixSeconds {
                    return a.updatedAtUnixSeconds > b.updatedAtUnixSeconds
                }
                return a.sessionId < b.sessionId
            }
            if nextSessions.count > CodingAgentProbeLogic.maxHookSessions {
                nextSessions = Array(nextSessions.prefix(CodingAgentProbeLogic.maxHookSessions))
            }

            let feed = RawAgentEventFeed(generatedAtUnixSeconds: nowUnixSeconds, sessions: nextSessions)
            let payload = try encodeFeedJSON(feed)
            try writeAtomically(data: payload, toDirFd: dirFd, filename: feedFilename)
            return feed
        }
    }

    public static func clear(
        feedsDirectory: URL,
        nowUnixSeconds: Double = Date().timeIntervalSince1970
    ) throws {
        try withLockedFeedDirectory(feedsDirectory) { dirFd in
            let feed = RawAgentEventFeed(generatedAtUnixSeconds: nowUnixSeconds, sessions: [])
            let payload = try encodeFeedJSON(feed)
            try writeAtomically(data: payload, toDirFd: dirFd, filename: feedFilename)
        }
    }

    public static func encodeFeedJSON(_ feed: RawAgentEventFeed) throws -> Data {
        var sessionsPayload: [[String: Any]] = []
        sessionsPayload.reserveCapacity(feed.sessions.count)
        for s in feed.sessions {
            var obj: [String: Any] = [
                "sessionId": s.sessionId,
                "agent": s.agent.rawValue,
                "state": s.state.rawValue,
                "updatedAt": s.updatedAtUnixSeconds,
                "ttlSeconds": s.ttlSeconds,
            ]
            if let pid = s.pid { obj["pid"] = Int(pid) }
            if let start = s.startAbstime { obj["startAbstime"] = start }
            if let wt = s.worktree { obj["worktree"] = wt }
            if let tool = s.toolName { obj["toolName"] = tool }
            if let summary = s.summary { obj["summary"] = summary }
            sessionsPayload.append(obj)
        }
        let root: [String: Any] = [
            "schemaVersion": 1,
            "generatedAt": feed.generatedAtUnixSeconds,
            "sessions": sessionsPayload,
        ]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        guard data.count <= HardenedFeedReader.maxFeedBytes else {
            throw AgentEventStoreError("Encoded agent event feed exceeds 64 KiB limit")
        }
        return data
    }

    private static func withLockedFeedDirectory<T>(_ directoryURL: URL, _ body: (Int32) throws -> T) throws -> T {
        let fm = FileManager.default
        let parent = directoryURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        // Create feeds directory with owner-only 0700 if absent.
        if mkdir(directoryURL.path, 0o700) != 0 && errno != EEXIST {
            throw AgentEventStoreError("Cannot create feeds directory: \(String(cString: strerror(errno)))")
        }

        let dirFd = open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard dirFd >= 0 else {
            throw AgentEventStoreError("Feeds directory rejected (symlink or permissions)")
        }
        defer { close(dirFd) }

        var dirStat = stat()
        guard fstat(dirFd, &dirStat) == 0 else {
            throw AgentEventStoreError("Cannot stat feeds directory")
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR, dirStat.st_uid == geteuid() else {
            throw AgentEventStoreError("Feeds directory owner or type mismatch")
        }
        if (dirStat.st_mode & 0o077) != 0 {
            guard fchmod(dirFd, 0o700) == 0 else {
                throw AgentEventStoreError("Feeds directory must be mode 0700")
            }
        }

        let lockFd = openat(dirFd, lockFilename, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFd >= 0 else {
            throw AgentEventStoreError("Cannot open agent-events lock file")
        }
        defer {
            _ = flock(lockFd, LOCK_UN)
            close(lockFd)
        }
        var lockStat = stat()
        guard fstat(lockFd, &lockStat) == 0,
              (lockStat.st_mode & S_IFMT) == S_IFREG,
              lockStat.st_uid == geteuid() else {
            throw AgentEventStoreError("Agent-events lock file rejected")
        }
        while flock(lockFd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw AgentEventStoreError("Cannot acquire lock on agent-events feed")
        }
        return try body(dirFd)
    }

    private static func writeAtomically(data: Data, toDirFd dirFd: Int32, filename: String) throws {
        let tmpName = ".agent-events-\(UUID().uuidString).tmp"
        let fd = openat(dirFd, tmpName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw AgentEventStoreError("Cannot create temporary agent-events file")
        }
        var removedTemp = false
        defer {
            if !removedTemp {
                _ = unlinkat(dirFd, tmpName, 0)
            }
        }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw AgentEventStoreError("Write failed: \(String(cString: strerror(errno)))")
                    }
                    written += n
                }
            }
            _ = fchmod(fd, 0o600)
            close(fd)
        } catch {
            close(fd)
            throw error
        }
        guard renameat(dirFd, tmpName, dirFd, filename) == 0 else {
            throw AgentEventStoreError("Atomic rename failed: \(String(cString: strerror(errno)))")
        }
        removedTemp = true
    }
}

// MARK: - Pure Hook Payload Parsers (Claude Code & Codex)

public enum AgentHookParser {
    /// Incoming hook stdin payloads (e.g. Claude `PostToolUse` tool responses or Codex notify messages)
    /// can exceed 64 KiB even though Underlay extracts only small metadata fields and caps persisted
    /// `agent-events.json` at `HardenedFeedReader.maxFeedBytes` (64 KiB).
    public static let maxHookInputBytes = 4 * 1_048_576

    /// Parses a Claude Code hook JSON payload from stdin into a normalized `RawAgentEventEntry`.
    /// Never retains prompt/transcript bodies; extracts only event type, session ID, cwd, and tool name.
    public static func parseClaudeHook(
        data: Data,
        nowUnixSeconds: Double,
        fallbackPid: Int32? = nil,
        fallbackStartAbstime: UInt64? = nil,
        fallbackCwd: String? = nil,
        ttlSeconds: Double = CodingAgentProbeLogic.defaultHookTTLSeconds
    ) throws -> RawAgentEventEntry {
        guard data.count <= maxHookInputBytes else {
            throw AgentEventStoreError("Claude hook payload exceeds 4 MiB limit")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            throw AgentEventStoreError("Expected JSON object on stdin for --from-claude-hook")
        }
        let eventName = (root["hook_event_name"] as? String) ?? ""
        let notificationType = (root["notification_type"] as? String) ?? ""
        let toolName = (root["tool_name"] as? String)
            .map { CodingAgentProbeLogic.sanitize($0, maxLength: 24) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let cwd = (root["cwd"] as? String)
            .map { CodingAgentProbeLogic.sanitize($0, maxLength: 512) }
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallbackCwd
        let rawSession = (root["session_id"] as? String)
            .map { CodingAgentProbeLogic.sanitize($0, maxLength: 48) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let sessionId = rawSession ?? "claude-\(fallbackPid ?? 0)"

        let state: AgentHookEventState
        var summary: String? = nil
        switch eventName {
        case "PermissionRequest":
            state = .waitingApproval
            summary = toolName.map { "Approve \($0)" } ?? "Permission requested"
        case "PreToolUse":
            state = .tool
            summary = toolName.map { "Running \($0)" }
        case "PostToolUse", "UserPromptSubmit":
            state = .thinking
        case "PostToolUseFailure":
            state = .thinking
            summary = toolName.map { "\($0) failed" } ?? "Tool failed"
        case "Notification":
            switch notificationType {
            case "permission_prompt":
                state = .waitingApproval
                summary = toolName.map { "Approve \($0)" } ?? "Permission prompt"
            case "idle_prompt", "elicitation_dialog":
                state = .waitingInput
                summary = "Waiting for reply"
            default:
                state = .waitingInput
            }
        case "Stop", "SubagentStop":
            state = .idle
        case "SessionEnd":
            state = .done
        default:
            state = .thinking
        }

        return RawAgentEventEntry(
            sessionId: sessionId,
            agent: .claude,
            pid: fallbackPid,
            startAbstime: fallbackStartAbstime,
            worktree: cwd,
            state: state,
            toolName: toolName,
            summary: summary,
            updatedAtUnixSeconds: nowUnixSeconds,
            ttlSeconds: ttlSeconds
        )
    }

    /// Parses a Codex notify JSON payload (argv or stdin) into a normalized `RawAgentEventEntry`.
    public static func parseCodexHook(
        data: Data,
        nowUnixSeconds: Double,
        fallbackPid: Int32? = nil,
        fallbackStartAbstime: UInt64? = nil,
        fallbackCwd: String? = nil,
        ttlSeconds: Double = CodingAgentProbeLogic.defaultHookTTLSeconds
    ) throws -> RawAgentEventEntry {
        guard data.count <= maxHookInputBytes else {
            throw AgentEventStoreError("Codex hook payload exceeds 4 MiB limit")
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            throw AgentEventStoreError("Expected JSON object for --from-codex-hook")
        }
        let typeName = ((root["type"] as? String) ?? (root["event"] as? String) ?? "").lowercased()
        let rawSession = ((root["thread-id"] as? String) ?? (root["session_id"] as? String) ?? (root["thread_id"] as? String))
            .map { CodingAgentProbeLogic.sanitize($0, maxLength: 48) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let sessionId = rawSession ?? "codex-\(fallbackPid ?? 0)"
        let cwd = (root["cwd"] as? String)
            .map { CodingAgentProbeLogic.sanitize($0, maxLength: 512) }
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallbackCwd
        let toolName = ((root["tool_name"] as? String) ?? (root["tool"] as? String))
            .map { CodingAgentProbeLogic.sanitize($0, maxLength: 24) }
            .flatMap { $0.isEmpty ? nil : $0 }

        let state: AgentHookEventState
        var summary: String? = nil
        switch typeName {
        case "approval-requested", "permission_request", "waiting_approval":
            state = .waitingApproval
            summary = toolName.map { "Approve \($0)" } ?? "Approval requested"
        case "agent-turn-complete", "turn-complete", "waiting_input":
            state = .waitingInput
            summary = "Turn complete"
        case "tool-start", "tool_use", "tool":
            state = .tool
            summary = toolName.map { "Running \($0)" }
        case "turn-start", "thinking":
            state = .thinking
        case "error", "turn-failed":
            state = .error
            summary = "Codex error"
        case "session-end", "done":
            state = .done
        default:
            state = .waitingInput
        }

        return RawAgentEventEntry(
            sessionId: sessionId,
            agent: .codex,
            pid: fallbackPid,
            startAbstime: fallbackStartAbstime,
            worktree: cwd,
            state: state,
            toolName: toolName,
            summary: summary,
            updatedAtUnixSeconds: nowUnixSeconds,
            ttlSeconds: ttlSeconds
        )
    }
}

// MARK: - Non-Destructive Hook Installer (Claude Code & Codex)

public enum AgentHookInstaller {
    public static let claudeHookEvents: [String] = [
        "PreToolUse",
        "PostToolUse",
        "PostToolUseFailure",
        "PermissionRequest",
        "Notification",
        "UserPromptSubmit",
        "Stop",
        "SessionEnd",
    ]

    public static let claudeHookMarker = "agent-event --from-claude-hook"

    public static func shellQuoted(_ path: String) -> String {
        let safeSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-"))
        if !path.isEmpty && path.unicodeScalars.allSatisfy({ safeSet.contains($0) }) {
            return path
        }
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    public static func claudeCommand(cliPath: String) -> String {
        "\(shellQuoted(cliPath)) \(claudeHookMarker)"
    }

    /// Returns true only when `command` is a standalone Underlay Claude hook invocation
    /// (`<underlay-cli> agent-event --from-claude-hook`) with no chained shell commands or extra flags.
    public static func isStandaloneUnderlayClaudeCommand(_ command: String, cliPath: String? = nil) -> Bool {
        guard !command.contains("\n"), !command.contains("\r") else { return false }
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        let suffix = " " + claudeHookMarker
        guard trimmed.hasSuffix(suffix) else { return false }
        let exePart = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        guard !exePart.isEmpty else { return false }

        let resolvedExe: String
        if exePart.hasPrefix("'") {
            guard exePart.count >= 2, exePart.hasSuffix("'") else { return false }
            let chars = Array(exePart)
            var unescaped = ""
            var idx = 1
            let end = chars.count - 1
            while idx < end {
                if chars[idx] == "'" {
                    guard idx + 3 < end,
                          chars[idx + 1] == "\\",
                          chars[idx + 2] == "'",
                          chars[idx + 3] == "'" else {
                        return false
                    }
                    unescaped.append("'")
                    idx += 4
                } else {
                    unescaped.append(chars[idx])
                    idx += 1
                }
            }
            resolvedExe = unescaped
        } else if exePart.hasPrefix("\"") {
            guard exePart.count >= 2, exePart.hasSuffix("\"") else { return false }
            let inner = exePart.dropFirst().dropLast()
            for ch in inner {
                if ch == "\"" || ch == "`" || ch == "$" || ch == "\\" { return false }
            }
            resolvedExe = String(inner)
        } else {
            let forbidden = CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: ";&|<>()`$\"'\\=*?[]#~!")
            )
            guard exePart.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else { return false }
            resolvedExe = exePart
        }

        guard !resolvedExe.isEmpty else { return false }
        let base = (resolvedExe as NSString).lastPathComponent
        if base == "underlay-cli" {
            return true
        }
        if let cliPath, !cliPath.isEmpty, resolvedExe == cliPath {
            return true
        }
        return false
    }

    /// Validates `existingData` (if present) and returns a safe JSON preview of only the
    /// Underlay hook entries to be added or updated — never emitting `env` or other user settings.
    public static func claudeDryRunPreview(existingData: Data?, cliPath: String) throws -> Data {
        _ = try mergeClaudeSettings(existingData: existingData, cliPath: cliPath)
        let command = claudeCommand(cliPath: cliPath)
        let entry: [String: Any] = [
            "matcher": "*",
            "hooks": [
                [
                    "type": "command",
                    "command": command,
                ]
            ],
        ]
        var previewHooks: [String: Any] = [:]
        for eventName in claudeHookEvents {
            previewHooks[eventName] = [entry]
        }
        let payload: [String: Any] = ["hooks": previewHooks]
        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var out = data
        out.append(0x0A)
        return out
    }

    /// Non-destructively merges Underlay's Claude Code hook entries into an existing `settings.json`
    /// payload while preserving all unrelated settings and hooks. Idempotent across re-runs.
    public static func mergeClaudeSettings(existingData: Data?, cliPath: String) throws -> Data {
        var root: [String: Any]
        if let existingData, !existingData.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: existingData, options: []) as? [String: Any] else {
                throw AgentEventStoreError("Existing Claude settings.json root must be a JSON object")
            }
            root = parsed
        } else {
            root = [:]
        }

        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        let command = claudeCommand(cliPath: cliPath)
        let underlayEntry: [String: Any] = [
            "matcher": "*",
            "hooks": [
                [
                    "type": "command",
                    "command": command,
                ]
            ],
        ]

        for eventName in claudeHookEvents {
            let existingList = (hooks[eventName] as? [[String: Any]]) ?? []
            var list: [[String: Any]] = []
            list.reserveCapacity(existingList.count + 1)
            // Remove only standalone installer-generated Underlay hook entries so sibling
            // commands and user-authored compound commands survive repeated `--apply` runs.
            for item in existingList {
                guard let inner = item["hooks"] as? [[String: Any]] else {
                    list.append(item)
                    continue
                }
                let filteredInner = inner.filter { hookItem in
                    guard let cmd = hookItem["command"] as? String else { return true }
                    return !isStandaloneUnderlayClaudeCommand(cmd, cliPath: cliPath)
                }
                if filteredInner.isEmpty {
                    continue
                }
                var updatedItem = item
                updatedItem["hooks"] = filteredInner
                list.append(updatedItem)
            }
            list.append(underlayEntry)
            hooks[eventName] = list
        }
        root["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var out = data
        out.append(0x0A)
        return out
    }

    /// Returns a clean Codex `~/.codex/config.toml` notify snippet.
    public static func codexNotifySnippet(cliPath: String) -> String {
        let escaped = cliPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        # Add to ~/.codex/config.toml:
        notify = ["\(escaped)", "agent-event", "--from-codex-hook"]
        """
    }
}
