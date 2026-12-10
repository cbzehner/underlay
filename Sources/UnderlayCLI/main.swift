import ColorSync
import CoreGraphics
import Darwin
import Foundation
import IOKit.ps
import TelemetryCore
import UnderlayRuntime

let usage = """
Usage: underlay-cli [--once | --watch | --bench] [--interval-ms N] [--count N] [--iterations N] [--json]
       underlay-cli metrics [--json]
       underlay-cli list-packs [--json]
       underlay-cli list-themes [--themes-dir PATH] [--json]
       underlay-cli theme lint [path|id] [--all] [--strict] [--themes-dir PATH] [--json]
       underlay-cli calibrate [--config PATH] [--json]
       underlay-cli validate-pack <path|builtin:id> [--theme ID|PATH] [--all-aspects] [--json]
       underlay-cli simulate <path|builtin:id> [metric=value ...] [--mode full|compact] [--theme ID|PATH]
       underlay-cli record <path|-> [--interval-ms N] [--count N] [--duration-s N]
       underlay-cli replay <trace.ndjson> [--pack <path|builtin:id>] [--theme ID|PATH] [--mode full|compact] [--hitmap] [--json]
       underlay-cli bench [--trace <trace.ndjson>] [--pack <path|builtin:id>] [--theme ID|PATH] [--mode full|compact] [--iterations N] [--json]
       underlay-cli agent-event --agent <kind> --state <state> [--session ID] [--worktree PATH] [--pid N] [--tool NAME] [--summary TEXT] [--ttl N] [--feeds-dir PATH] [--json]
       underlay-cli agent-event --from-claude-hook [--feeds-dir PATH] [--json]
       underlay-cli agent-event --from-codex-hook [JSON] [--feeds-dir PATH] [--json]
       underlay-cli agent install <claude|codex> [--apply] [--settings PATH] [--cli-path PATH] [--json]
       underlay-cli agent clear [--feeds-dir PATH] [--json]
  --once       Sample twice and print a summary (default; interval 500 ms)
  --watch      Print each sample (default interval 2000 ms; count 0 runs forever)
  --bench      Measure synchronous sampling (default 1000 iterations)
  --json       Print output as JSON
"""
func printJSON(_ value: Any) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}
func groupName(_ group: MetricGroup) -> String {
    var names: [String] = []
    if group.contains(.coreFast) { names.append("coreFast") }
    if group.contains(.perCore) { names.append("perCore") }
    if group.contains(.network) { names.append("network") }
    if group.contains(.processes) { names.append("processes") }
    if group.contains(.power) { names.append("power") }
    if group.contains(.storage) { names.append("storage") }
    if group.contains(.storagePurgeable) { names.append("storagePurgeable") }
    if group.contains(.aiQuotas) { names.append("aiQuotas") }
    if group.contains(.networkRoute) { names.append("networkRoute") }
    if group.contains(.codingAgents) { names.append("codingAgents") }
    if group.contains(.devPulse) { names.append("devPulse") }
    if group.contains(.devPorts) { names.append("devPorts") }
    if group.contains(.egressAtlas) { names.append("egressAtlas") }
    return names.isEmpty ? "coreFast" : names.joined(separator: ",")
}
func readBoundedStdin(maxBytes: Int = AgentHookParser.maxHookInputBytes) throws -> Data {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = buf.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.read(STDIN_FILENO, base, raw.count)
        }
        if n > 0 {
            if data.count + n > maxBytes {
                throw AgentEventStoreError("Hook stdin payload exceeds \(maxBytes) byte limit")
            }
            data.append(contentsOf: buf[0..<n])
        } else if n == 0 {
            break
        } else {
            if errno == EINTR { continue }
            throw AgentEventStoreError("Failed reading stdin (\(errno))")
        }
    }
    return data
}

func findAncestorAgentProcess(expected: CodingAgentKind) -> (pid: Int32, startAbstime: UInt64)? {
    let probe = DarwinProcessProbe()
    var cursor = getppid()
    for _ in 0..<8 {
        guard cursor > 1 else { break }
        if let procName = probe.name(pid: cursor) {
            let execPath = probe.executablePath(pid: cursor)
            if CodingAgentProbeLogic.classifyDirect(processName: procName, executablePath: execPath) == expected {
                if case .usage(let u) = probe.readUsage(pid: cursor) {
                    return (cursor, u.startAbstime)
                }
                return (cursor, 0)
            }
            if CodingAgentProbeLogic.isScriptRuntime(processName: procName) {
                let argv = probe.argvPrefix(pid: cursor, maxArgs: 4)
                if CodingAgentProbeLogic.classifyWrapped(argvPrefix: argv) == expected {
                    if case .usage(let u) = probe.readUsage(pid: cursor) {
                        return (cursor, u.startAbstime)
                    }
                    return (cursor, 0)
                }
            }
        }
        guard let next = probe.parentPid(pid: cursor), next != cursor else { break }
        cursor = next
    }
    return nil
}

func resolveCLITheme(_ raw: String, themesDir: URL = UnderlayConfig.defaultThemesDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())) throws -> PackTheme {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let builtIn = PackThemeID.parse(trimmed) {
        return PackTheme.theme(for: builtIn)
    }
    let store = ThemeStore(themesDirectory: themesDir)
    if let user = store.theme(forKey: trimmed) {
        return user
    }
    let expanded = (trimmed as NSString).expandingTildeInPath
    let url = URL(fileURLWithPath: expanded).standardizedFileURL
    if trimmed.contains("/") || ["json", "json5", "jsonc"].contains(url.pathExtension.lowercased()) || FileManager.default.fileExists(atPath: url.path) {
        let data = try ThemeCompiler.loadThemeFile(at: url)
        return try ThemeCompiler.compile(data: data, fileURL: url).get()
    }
    throw ThemeValidationError("Unknown theme '\(trimmed)'")
}

let commandArgs = Array(CommandLine.arguments.dropFirst())
if let command = commandArgs.first, ["metrics", "list-packs", "list-themes", "theme", "calibrate", "validate-pack", "simulate", "record", "replay", "bench", "agent-event", "agent"].contains(command) {
    let options = Array(commandArgs.dropFirst()), asJSON = options.contains("--json")
    do {
        if command == "agent-event" {
            var agentKind: CodingAgentKind? = nil
            var hookState: AgentHookEventState? = nil
            var sessionId: String? = nil
            var worktree: String? = nil
            var explicitPid: Int32? = nil
            var toolName: String? = nil
            var summary: String? = nil
            var ttlSeconds: Double = CodingAgentProbeLogic.defaultHookTTLSeconds
            var feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
            var fromClaudeHook = false
            var fromCodexHook = false
            var codexInlineJSON: String? = nil

            var i = 0
            while i < options.count {
                let tok = options[i]; i += 1
                switch tok {
                case "--json": continue
                case "--from-claude-hook": fromClaudeHook = true
                case "--from-codex-hook":
                    fromCodexHook = true
                    if i < options.count && !options[i].hasPrefix("--") {
                        codexInlineJSON = options[i]; i += 1
                    }
                case "--agent":
                    guard i < options.count, let k = CodingAgentKind.parse(options[i]) else {
                        throw PackValidationError("Invalid --agent (expected claude|codex|agy|pi|opencode|aider|cursor-agent)")
                    }
                    agentKind = k; i += 1
                case "--state":
                    guard i < options.count, let st = AgentHookEventState.parse(options[i]) else {
                        throw PackValidationError("Invalid --state (expected thinking|tool|waiting_approval|waiting_input|idle|error|done)")
                    }
                    hookState = st; i += 1
                case "--session":
                    guard i < options.count else { throw PackValidationError("Missing value for --session") }
                    sessionId = options[i]; i += 1
                case "--worktree":
                    guard i < options.count else { throw PackValidationError("Missing value for --worktree") }
                    worktree = (options[i] as NSString).expandingTildeInPath; i += 1
                case "--pid":
                    guard i < options.count, let p = Int32(options[i]), p >= 2 else {
                        throw PackValidationError("Invalid --pid (must be >= 2)")
                    }
                    explicitPid = p; i += 1
                case "--tool":
                    guard i < options.count else { throw PackValidationError("Missing value for --tool") }
                    toolName = options[i]; i += 1
                case "--summary":
                    guard i < options.count else { throw PackValidationError("Missing value for --summary") }
                    summary = options[i]; i += 1
                case "--ttl":
                    guard i < options.count, let t = Double(options[i]), t.isFinite, t >= 10, t <= 86_400 else {
                        throw PackValidationError("Invalid --ttl (10..86400)")
                    }
                    ttlSeconds = t; i += 1
                case "--feeds-dir":
                    guard i < options.count else { throw PackValidationError("Missing value for --feeds-dir") }
                    feedsDir = URL(fileURLWithPath: (options[i] as NSString).expandingTildeInPath, isDirectory: true); i += 1
                default:
                    throw PackValidationError("Unknown agent-event option '\(tok)'")
                }
            }

            let nowUnix = Date().timeIntervalSince1970
            let entry: RawAgentEventEntry
            if fromClaudeHook {
                let rawData = try readBoundedStdin()
                let ancestor = explicitPid == nil ? findAncestorAgentProcess(expected: .claude) : nil
                let resolvedPid = explicitPid ?? ancestor?.pid
                let resolvedStart: UInt64?
                if let p = explicitPid, case .usage(let u) = DarwinProcessProbe().readUsage(pid: p) {
                    resolvedStart = u.startAbstime
                } else {
                    resolvedStart = ancestor?.startAbstime
                }
                entry = try AgentHookParser.parseClaudeHook(
                    data: rawData,
                    nowUnixSeconds: nowUnix,
                    fallbackPid: resolvedPid,
                    fallbackStartAbstime: resolvedStart,
                    fallbackCwd: worktree ?? FileManager.default.currentDirectoryPath,
                    ttlSeconds: ttlSeconds
                )
            } else if fromCodexHook {
                let rawData: Data
                if let inline = codexInlineJSON {
                    rawData = Data(inline.utf8)
                } else {
                    rawData = try readBoundedStdin()
                }
                let ancestor = explicitPid == nil ? findAncestorAgentProcess(expected: .codex) : nil
                let resolvedPid = explicitPid ?? ancestor?.pid
                let resolvedStart: UInt64?
                if let p = explicitPid, case .usage(let u) = DarwinProcessProbe().readUsage(pid: p) {
                    resolvedStart = u.startAbstime
                } else {
                    resolvedStart = ancestor?.startAbstime
                }
                entry = try AgentHookParser.parseCodexHook(
                    data: rawData,
                    nowUnixSeconds: nowUnix,
                    fallbackPid: resolvedPid,
                    fallbackStartAbstime: resolvedStart,
                    fallbackCwd: worktree ?? FileManager.default.currentDirectoryPath,
                    ttlSeconds: ttlSeconds
                )
            } else {
                guard let agentKind else { throw PackValidationError("Missing --agent") }
                guard let hookState else { throw PackValidationError("Missing --state") }
                let resolvedStart: UInt64?
                if let p = explicitPid, case .usage(let u) = DarwinProcessProbe().readUsage(pid: p) {
                    resolvedStart = u.startAbstime
                } else {
                    resolvedStart = nil
                }
                let sid = sessionId ?? "\(agentKind.rawValue)-\(explicitPid.map(String.init) ?? "default")"
                entry = RawAgentEventEntry(
                    sessionId: sid,
                    agent: agentKind,
                    pid: explicitPid,
                    startAbstime: resolvedStart,
                    worktree: worktree ?? FileManager.default.currentDirectoryPath,
                    state: hookState,
                    toolName: toolName,
                    summary: summary,
                    updatedAtUnixSeconds: nowUnix,
                    ttlSeconds: ttlSeconds
                )
            }

            let feed = try AgentEventStore.record(entry: entry, feedsDirectory: feedsDir, nowUnixSeconds: nowUnix)
            if asJSON {
                try printJSON([
                    "ok": true,
                    "sessionId": entry.sessionId,
                    "agent": entry.agent.rawValue,
                    "state": entry.state.rawValue,
                    "activeSessions": feed.sessions.count,
                    "feedPath": feedsDir.appendingPathComponent(AgentEventStore.feedFilename).path,
                ])
            } else if !fromClaudeHook && !fromCodexHook {
                print("Recorded \(entry.agent.rawValue) [\(entry.state.rawValue)] session=\(entry.sessionId) (\(feed.sessions.count) active)")
            }
        } else if command == "agent" {
            guard let sub = options.first else {
                throw PackValidationError("Expected agent <install|clear> ...")
            }
            if sub == "clear" {
                var feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
                var i = 1
                while i < options.count {
                    let tok = options[i]; i += 1
                    if tok == "--json" { continue }
                    if tok == "--feeds-dir" {
                        guard i < options.count else { throw PackValidationError("Missing value for --feeds-dir") }
                        feedsDir = URL(fileURLWithPath: (options[i] as NSString).expandingTildeInPath, isDirectory: true); i += 1
                    } else {
                        throw PackValidationError("Unknown agent clear option '\(tok)'")
                    }
                }
                try AgentEventStore.clear(feedsDirectory: feedsDir)
                if asJSON {
                    try printJSON(["ok": true, "feedPath": feedsDir.appendingPathComponent(AgentEventStore.feedFilename).path])
                } else {
                    print("Cleared \(feedsDir.appendingPathComponent(AgentEventStore.feedFilename).path)")
                }
            } else if sub == "install" {
                guard options.count >= 2 else {
                    throw PackValidationError("Expected agent install <claude|codex> [--apply] [--settings PATH] [--cli-path PATH] [--json]")
                }
                let targetAgent = options[1].lowercased()
                guard targetAgent == "claude" || targetAgent == "codex" else {
                    throw PackValidationError("Unsupported agent '\(targetAgent)' (supported: claude, codex)")
                }
                var apply = false
                var settingsPath: String? = nil
                var cliPath: String? = nil
                var i = 2
                while i < options.count {
                    let tok = options[i]; i += 1
                    if tok == "--json" { continue }
                    if tok == "--apply" { apply = true; continue }
                    guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                    let val = options[i]; i += 1
                    switch tok {
                    case "--settings": settingsPath = (val as NSString).expandingTildeInPath
                    case "--cli-path": cliPath = (val as NSString).expandingTildeInPath
                    default: throw PackValidationError("Unknown agent install option '\(tok)'")
                    }
                }
                let resolvedCLI: String
                if let cliPath, !cliPath.isEmpty {
                    resolvedCLI = cliPath
                } else {
                    let arg0 = CommandLine.arguments[0]
                    if arg0.hasPrefix("/") {
                        resolvedCLI = URL(fileURLWithPath: arg0).standardizedFileURL.path
                    } else if arg0.contains("/") {
                        resolvedCLI = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                            .appendingPathComponent(arg0).standardizedFileURL.path
                    } else {
                        resolvedCLI = arg0
                    }
                }
                if targetAgent == "claude" {
                    let requestedURL = URL(fileURLWithPath: settingsPath ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json").path)
                    var targetURL = requestedURL
                    var existing: Data? = nil
                    var lst = stat()
                    if lstat(requestedURL.path, &lst) == 0 {
                        if (lst.st_mode & S_IFMT) == S_IFLNK {
                            // Follow symlinks so dotfile-managed settings files are updated in place
                            // rather than replaced with a detached regular file.
                            var st = stat()
                            guard stat(requestedURL.path, &st) == 0 else {
                                throw AgentEventStoreError("Claude settings symlink is dangling or unreadable: \(requestedURL.path)")
                            }
                            targetURL = requestedURL.resolvingSymlinksInPath()
                        }
                        // Propagate read errors (EACCES, I/O errors) rather than treating them as missing.
                        existing = try Data(contentsOf: targetURL)
                    } else if errno != ENOENT {
                        throw AgentEventStoreError("Cannot inspect \(requestedURL.path): \(String(cString: strerror(errno)))")
                    }
                    let merged = try AgentHookInstaller.mergeClaudeSettings(existingData: existing, cliPath: resolvedCLI)
                    if apply {
                        let parent = targetURL.deletingLastPathComponent()
                        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                        let tmpURL = parent.appendingPathComponent(".underlay-settings-\(UUID().uuidString).tmp")
                        defer { try? FileManager.default.removeItem(at: tmpURL) }
                        let fd = open(tmpURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
                        guard fd >= 0 else { throw AgentEventStoreError("Cannot create temp settings file") }
                        do {
                            try merged.withUnsafeBytes { raw in
                                guard let base = raw.baseAddress else { return }
                                var written = 0
                                while written < raw.count {
                                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                                    if n < 0 {
                                        if errno == EINTR { continue }
                                        throw AgentEventStoreError("Write failed (\(errno))")
                                    }
                                    written += n
                                }
                            }
                            close(fd)
                        } catch {
                            close(fd)
                            throw error
                        }
                        guard rename(tmpURL.path, targetURL.path) == 0 else {
                            throw AgentEventStoreError("Atomic rename failed (\(errno))")
                        }
                    }
                    if asJSON {
                        try printJSON([
                            "agent": "claude",
                            "applied": apply,
                            "settingsPath": targetURL.path,
                            "command": AgentHookInstaller.claudeCommand(cliPath: resolvedCLI),
                            "events": AgentHookInstaller.claudeHookEvents,
                        ])
                    } else if apply {
                        print("Installed Claude Code hooks in \(targetURL.path)")
                        print("Command: \(AgentHookInstaller.claudeCommand(cliPath: resolvedCLI))")
                    } else {
                        let preview = try AgentHookInstaller.claudeDryRunPreview(existingData: existing, cliPath: resolvedCLI)
                        print("Preview (dry-run) of Underlay hooks to merge into \(targetURL.path):")
                        print(String(decoding: preview, as: UTF8.self))
                        print("Existing unrelated settings and hooks will be preserved. Re-run with --apply to write atomically.")
                    }
                } else {
                    let snippet = AgentHookInstaller.codexNotifySnippet(cliPath: resolvedCLI)
                    let targetPath = settingsPath ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml").path
                    if asJSON {
                        try printJSON([
                            "agent": "codex",
                            "applied": false,
                            "settingsPath": targetPath,
                            "snippet": snippet,
                        ])
                    } else {
                        if apply {
                            print("Codex uses TOML (\(targetPath)). Add this line at top level:")
                        } else {
                            print("Codex hook snippet for \(targetPath):")
                        }
                        print(snippet)
                    }
                }
            } else {
                throw PackValidationError("Unknown agent subcommand '\(sub)' (expected install|clear)")
            }
        } else if command == "record" {
            guard let target = options.first, !target.hasPrefix("--") || target == "-" else {
                throw PackValidationError("Expected record <path|-> [--interval-ms N] [--count N] [--duration-s N]")
            }
            var recIntervalMs: UInt64 = 1000
            var recCount: Int? = nil
            var recDurationSec: Double? = nil
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                let val = options[i]; i += 1
                switch tok {
                case "--interval-ms":
                    guard let n = Int(val), n >= 100, n <= Int(UInt32.max / 1000) else { throw PackValidationError("Invalid --interval-ms (100..\(UInt32.max / 1000))") }
                    recIntervalMs = UInt64(n)
                case "--count":
                    guard let n = Int(val), n > 0, n <= TelemetryTraceCodec.maxRecordCount else { throw PackValidationError("Invalid --count (1..\(TelemetryTraceCodec.maxRecordCount))") }
                    recCount = n
                case "--duration-s":
                    guard let d = Double(val), d.isFinite, d > 0, d <= 86_400 else {
                        throw PackValidationError("Invalid --duration-s (0..86400)")
                    }
                    recDurationSec = d
                default:
                    throw PackValidationError("Unknown record option '\(tok)'")
                }
            }
            let effectiveCount = recCount ?? (recDurationSec == nil ? 10 : TelemetryTraceCodec.maxRecordCount)
            let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
            let tb = DarwinProcessProbe.timebase()
            let gap = max(60.0, Double(recIntervalMs) / 1000.0 * 2.5)
            let procSampler = ProcessSampler(probe: DarwinProcessProbe(), timebaseNumer: tb.numer, timebaseDenom: tb.denom, maxSampleGapSeconds: gap, topLimit: 16)
            let recEngine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: feedsDir), maxSampleGapSeconds: gap, processSampler: procSampler)
            let recCaps: SampleCapabilities = [.coreFast, .perCore, .network, .processes, .power, .storage, .aiQuotas, .networkRoute, .codingAgents, .devPulse, .devPorts, .egressAtlas]
            let recFullCaps: SampleCapabilities = recCaps.union([.storagePurgeable])

            // Warm baseline so recorded snapshots carry real deltas immediately.
            _ = recEngine.sample(at: DarwinSystemProbe.monotonicContinuousNanoseconds(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: recCaps)
            // Stream line-by-line to a 0600 temp file (O(1) memory, atomic rename on completion)
            // or directly to stdout for `-`.
            let startedNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
            let deadlineNs: UInt64? = recDurationSec.map { startedNs &+ UInt64(($0 * 1e9).rounded()) }
            var outURL: URL? = nil
            var tmpURL: URL? = nil
            var outFD: Int32 = -1
            if target != "-" {
                let resolved = URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
                let dir = resolved.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let temp = dir.appendingPathComponent(".underlay-trace-\(UUID().uuidString).tmp")
                let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                guard fd >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                outURL = resolved
                tmpURL = temp
                outFD = fd
            }
            defer {
                if outFD >= 0 { close(outFD) }
                if let tmpURL { try? FileManager.default.removeItem(at: tmpURL) }
            }
            func writeAll(_ data: Data, to fd: Int32) throws {
                try data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var written = 0
                    while written < raw.count {
                        let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                        if n < 0 {
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        written += n
                    }
                }
            }
            var recordedCount = 0
            var lastPurgeNs: UInt64 = 0
            for idx in 0..<effectiveCount {
                let waitMs: UInt64 = (idx == 0) ? min(recIntervalMs, 400) : recIntervalMs
                let nowBeforeSleep = DarwinSystemProbe.monotonicContinuousNanoseconds()
                if let deadline = deadlineNs {
                    if idx > 0 {
                        if nowBeforeSleep >= deadline { break }
                        let remainingNs = deadline - nowBeforeSleep
                        if waitMs &* 1_000_000 > remainingNs { break }
                    } else if nowBeforeSleep < deadline {
                        let remainingMs = (deadline - nowBeforeSleep) / 1_000_000
                        let cappedWaitMs = min(waitMs, remainingMs)
                        if cappedWaitMs > 0 { usleep(useconds_t(cappedWaitMs * 1000)) }
                    }
                } else {
                    usleep(useconds_t(waitMs * 1000))
                }
                if deadlineNs != nil && idx > 0 {
                    usleep(useconds_t(waitMs * 1000))
                }
                let t = DarwinSystemProbe.monotonicContinuousNanoseconds()
                let needPurge = (lastPurgeNs == 0 || (t > lastPurgeNs && t - lastPurgeNs >= 30_000_000_000))
                if needPurge { lastPurgeNs = t }
                let snap = recEngine.sample(at: t, wallUnixSeconds: Date().timeIntervalSince1970, capabilities: needPurge ? recFullCaps : recCaps)
                let line = try TelemetryTraceCodec.encodeLine(snap)
                if target == "-" {
                    print(line)
                    fflush(stdout)
                } else {
                    try writeAll(Data((line + "\n").utf8), to: outFD)
                }
                recordedCount += 1
            }
            if let outURL, let tmpPath = tmpURL?.path {
                guard recordedCount > 0 else {
                    throw TelemetryTraceError("Trace contains no snapshot records")
                }
                close(outFD)
                outFD = -1
                guard rename(tmpPath, outURL.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                tmpURL = nil
                fputs("Recorded \(recordedCount) samples to \(outURL.path)\n", stderr)
            }
        } else if command == "replay" {
            guard let tracePath = options.first, !tracePath.hasPrefix("--") else {
                throw PackValidationError("Expected replay <trace.ndjson> [--pack <path|builtin:id>] [--theme ID] [--mode full|compact] [--hitmap] [--json]")
            }
            var packTarget = "builtin:\(BuiltInPacks.defaultID)"
            var theme: PackTheme? = nil
            var replayMode = PackMode.full
            var showHitMap = false
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--json" { continue }
                if tok == "--hitmap" { showHitMap = true; continue }
                guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                let val = options[i]; i += 1
                switch tok {
                case "--pack": packTarget = val
                case "--theme":
                    theme = try resolveCLITheme(val)
                case "--mode":
                    guard let m = PackMode(rawValue: val.lowercased()) else { throw PackValidationError("Invalid --mode '\(val)'") }
                    replayMode = m
                default:
                    throw PackValidationError("Unknown replay option '\(tok)'")
                }
            }
            let traceURL = URL(fileURLWithPath: (tracePath as NSString).expandingTildeInPath)
            let snapshots = try TelemetryTraceCodec.loadNDJSON(from: traceURL)
            let pack = try PackCompiler.compileTarget(packTarget, theme: theme)
            let fixture = PackCompiler.standardDisplayFixtures[0]
            let result = try TelemetryTraceReplayer.evaluate(
                snapshots: snapshots,
                pack: pack,
                mode: replayMode,
                displaySize: fixture.size,
                visibleRect: fixture.visibleRect,
                backingScale: fixture.backingScale
            )
            if asJSON {
                let transitions: [[String: Any]] = result.ruleTransitions.map {
                    ["frameIndex": $0.frameIndex, "monotonicNs": $0.monotonicNs, "panel": $0.panelID, "chrome": $0.chrome.rawValue, "entered": $0.entered]
                }
                let lastSnap = snapshots.last
                let provenance: [[String: Any]] = result.finalProvenance.map { p in
                    [
                        "panel": p.panelID ?? "global",
                        "metric": p.metric.rawValue,
                        "level": p.attentionLevel.shortKey,
                        "consecutiveSamples": p.consecutiveSamples,
                        "onsetObservedAfterResume": p.onsetObservedAfterResume,
                        "explanation": p.explanation(nowMonotonicNs: lastSnap?.monotonicNs, nowWallUnixSeconds: lastSnap?.wallUnixSeconds),
                    ]
                }
                let events: [[String: Any]] = result.journalEvents.map { ev in
                    var dict: [String: Any] = [
                        "id": ev.id,
                        "monotonicNs": ev.monotonicNs,
                        "kind": ev.kind.rawValue,
                        "level": ev.level.shortKey,
                        "sourceKey": ev.sourceKey,
                        "summary": ev.summary,
                        "repeatCount": ev.repeatCount,
                    ]
                    if let detail = ev.detail { dict["detail"] = detail }
                    return dict
                }
                var payload: [String: Any] = [
                    "pack": pack.id,
                    "mode": replayMode.rawValue,
                    "theme": (theme ?? PackTheme.default).themeKey,
                    "frameCount": result.frameCount,
                    "attention": result.finalAttention.shortKey,
                    "provenance": provenance,
                    "events": events,
                    "hitMapTargets": result.finalHitMap.targets.count,
                    "ruleActivations": result.ruleActivations,
                    "ruleTransitions": transitions,
                    "collapseTransitions": result.collapseTransitions,
                    "projectedTableRows": result.projectedTableRows,
                    "renderedTexts": result.renderedTexts,
                    "avgEvalUs": result.avgEvalUs,
                    "p95EvalUs": result.p95EvalUs,
                ]
                if showHitMap {
                    payload["hitMap"] = result.finalHitMap.targets.map { t -> [String: Any] in
                        var d: [String: Any] = [
                            "id": t.id,
                            "panel": t.panelID,
                            "kind": t.kind.rawValue,
                            "title": t.title,
                            "level": t.attentionLevel.shortKey,
                            "rect": ["x": t.rect.x, "y": t.rect.y, "w": t.rect.width, "h": t.rect.height],
                            "actions": t.actions.map(\.label),
                        ]
                        if let why = t.whyHighlighted { d["why"] = why }
                        return d
                    }
                }
                try printJSON(payload)
            } else {
                print(String(format: "Replay %@ [%@/%@] attention=%@ frames=%d transitions=%d events=%d collapses=%d rows=%d avg=%.1fµs p95=%.1fµs",
                             pack.id, (theme ?? PackTheme.default).themeKey, replayMode.rawValue,
                             result.finalAttention.shortKey,
                             result.frameCount, result.ruleTransitions.count, result.journalEvents.count, result.collapseTransitions,
                             result.projectedTableRows, result.avgEvalUs, result.p95EvalUs))
                for t in result.ruleTransitions {
                    let verb = t.entered ? "ENTER" : "EXIT"
                    print("  #\(t.frameIndex) \(verb) panel=\(t.panelID) chrome=\(t.chrome.rawValue)")
                }
                if !result.finalProvenance.isEmpty {
                    let lastSnap = snapshots.last
                    print("  Why highlighted:")
                    for p in result.finalProvenance {
                        let scope = p.panelID ?? "global"
                        let why = p.explanation(nowMonotonicNs: lastSnap?.monotonicNs, nowWallUnixSeconds: lastSnap?.wallUnixSeconds)
                        print("    [\(p.attentionLevel.shortKey)] \(scope): \(why)")
                    }
                }
                if !result.journalEvents.isEmpty {
                    print("  Journal:")
                    for ev in result.journalEvents {
                        print("    [\(ev.level.shortKey)] \(ev.formattedLine())")
                    }
                }
                if showHitMap {
                    print("  HitMap (\(result.finalHitMap.targets.count) targets):")
                    for t in result.finalHitMap.targets {
                        let acts = t.actions.map(\.label).joined(separator: ", ")
                        print("    [\(t.kind.rawValue)/\(t.attentionLevel.shortKey)] \(t.title) @ (\(Int(t.rect.x)),\(Int(t.rect.y)) \(Int(t.rect.width))x\(Int(t.rect.height))) -> \(acts)")
                    }
                }
            }
        } else if command == "bench" {
            var tracePath: String? = nil
            var packTarget = "builtin:\(BuiltInPacks.defaultID)"
            var theme: PackTheme? = nil
            var benchMode = PackMode.full
            var benchIters: Int? = nil
            var i = 0
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--json" { continue }
                guard i < options.count else { throw PackValidationError("Missing value for \(tok)") }
                let val = options[i]; i += 1
                switch tok {
                case "--trace": tracePath = val
                case "--pack": packTarget = val
                case "--theme":
                    theme = try resolveCLITheme(val)
                case "--mode":
                    guard let m = PackMode(rawValue: val.lowercased()) else { throw PackValidationError("Invalid --mode '\(val)'") }
                    benchMode = m
                case "--iterations":
                    guard let n = Int(val), n > 0, n <= 100_000 else { throw PackValidationError("Invalid --iterations (1..100000)") }
                    benchIters = n
                default:
                    throw PackValidationError("Unknown bench option '\(tok)'")
                }
            }
            if let tracePath {
                let iters = benchIters ?? 50
                let traceURL = URL(fileURLWithPath: (tracePath as NSString).expandingTildeInPath)
                let snapshots = try TelemetryTraceCodec.loadNDJSON(from: traceURL)
                let pack = try PackCompiler.compileTarget(packTarget, theme: theme)
                let fixture = PackCompiler.standardDisplayFixtures[0]
                var allFrameTimesUs: [Double] = []
                allFrameTimesUs.reserveCapacity(snapshots.count * iters)
                for _ in 0..<iters {
                    let result = try TelemetryTraceReplayer.evaluate(
                        snapshots: snapshots,
                        pack: pack,
                        mode: benchMode,
                        displaySize: fixture.size,
                        visibleRect: fixture.visibleRect,
                        backingScale: fixture.backingScale
                    )
                    allFrameTimesUs.append(contentsOf: result.frameTimesUs)
                }
                allFrameTimesUs.sort()
                let totalFrames = allFrameTimesUs.count
                let avgFrameUs = allFrameTimesUs.isEmpty ? 0 : allFrameTimesUs.reduce(0, +) / Double(totalFrames)
                let p95FrameUs = nearestRankPercentile(allFrameTimesUs, fraction: 0.95)
                if asJSON {
                    try printJSON([
                        "kind": "trace-replay",
                        "pack": pack.id,
                        "theme": (theme ?? PackTheme.default).themeKey,
                        "mode": benchMode.rawValue,
                        "framesPerIteration": snapshots.count,
                        "iterations": iters,
                        "totalFrames": totalFrames,
                        "avgFrameUs": avgFrameUs,
                        "p95FrameUs": p95FrameUs,
                    ])
                } else {
                    print(String(format: "trace-bench %@ [%@/%@] avg %.2f µs/frame  p95 %.2f µs/frame (%d frames x %d iters)",
                                 pack.id, (theme ?? PackTheme.default).themeKey, benchMode.rawValue,
                                 avgFrameUs, p95FrameUs, snapshots.count, iters))
                }
            } else {
                let iters = benchIters ?? 1000
                let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
                let benchEngine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: feedsDir))
                let fastCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .networkRoute]
                var durations: [Double] = []
                durations.reserveCapacity(iters)
                for _ in 0..<iters {
                    let start = DarwinSystemProbe.monotonicContinuousNanoseconds()
                    _ = benchEngine.sample(at: start, capabilities: fastCaps)
                    let end = DarwinSystemProbe.monotonicContinuousNanoseconds()
                    durations.append(Double(end &- start) / 1000.0)
                }
                durations.sort()
                let avg = durations.reduce(0, +) / Double(iters)
                let p95 = durations[min(durations.count - 1, Int(ceil(Double(iters) * 0.95)) - 1)]
                if asJSON {
                    try printJSON(["kind": "live-sample", "iterations": iters, "avgUs": avg, "p95Us": p95])
                } else {
                    print(String(format: "avg %.2f µs  p95 %.2f µs (%d samples)", avg, p95, iters))
                }
            }
        } else if command == "metrics" {
            guard options.allSatisfy({ $0 == "--json" }) else { throw PackValidationError("Invalid metrics arguments") }
            let entries = MetricID.allCases.map { ["id": $0.rawValue, "kind": $0.kind.rawValue, "group": groupName($0.group), "summary": $0.summary] }
            if asJSON { try printJSON(entries) } else { for entry in entries { print("\(entry["id"]!)\t\(entry["kind"]!)\t\(entry["group"]!)\t\(entry["summary"]!)") } }
        } else if command == "list-packs" {
            guard options.allSatisfy({ $0 == "--json" }) else { throw PackValidationError("Invalid list-packs arguments") }
            let entries = BuiltInPacks.all.map { ["id": $0.id, "name": $0.name, "description": $0.description] }
            if asJSON { try printJSON(entries) } else { for pack in BuiltInPacks.all { print("\(pack.id)\t\(pack.name)\t\(pack.description)") } }
        } else if command == "list-themes" {
            var themesDir = UnderlayConfig.defaultThemesDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
            var i = 0
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--json" { continue }
                if tok == "--themes-dir" {
                    guard i < options.count else { throw ThemeValidationError("Missing value for --themes-dir") }
                    themesDir = URL(fileURLWithPath: (options[i] as NSString).expandingTildeInPath, isDirectory: true); i += 1
                } else {
                    throw ThemeValidationError("Unknown list-themes option '\(tok)'")
                }
            }
            let store = ThemeStore(themesDirectory: themesDir)
            let themes = store.allThemes()
            let entries: [[String: Any]] = themes.map { t in
                var entry: [String: Any] = [
                    "id": t.themeKey,
                    "name": t.name,
                    "source": t.isUserTheme ? "user" : "builtin",
                    "chrome": t.chrome.rawValue,
                    "description": t.description,
                ]
                if t.isUserTheme {
                    entry["extends"] = t.id.rawValue
                }
                return entry
            }
            if asJSON {
                try printJSON(entries)
            } else {
                for t in themes {
                    let src = t.isUserTheme ? "user" : "builtin"
                    print("\(t.themeKey)\t\(t.name)\t\(src)\t\(t.chrome.rawValue)\t\(t.description)")
                }
            }
        } else if command == "theme" {
            guard let sub = options.first else {
                throw ThemeValidationError("Expected theme lint [path|id] [--all] [--strict] [--themes-dir PATH] [--json]")
            }
            guard sub == "lint" else {
                throw ThemeValidationError("Unknown theme subcommand '\(sub)' (expected lint)")
            }
            var target: String? = nil
            var lintAll = false
            var strict = false
            var themesDir = UnderlayConfig.defaultThemesDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                switch tok {
                case "--json": continue
                case "--all": lintAll = true
                case "--strict": strict = true
                case "--themes-dir":
                    guard i < options.count else { throw ThemeValidationError("Missing value for --themes-dir") }
                    themesDir = URL(fileURLWithPath: (options[i] as NSString).expandingTildeInPath, isDirectory: true); i += 1
                default:
                    if tok.hasPrefix("--") || target != nil {
                        throw ThemeValidationError("Expected theme lint [path|id] [--all] [--strict] [--themes-dir PATH] [--json]")
                    }
                    target = tok
                }
            }
            let themesToLint: [PackTheme]
            let loadErrors: [String: String]
            if lintAll || target == nil {
                let store = ThemeStore(themesDirectory: themesDir)
                themesToLint = store.allThemes()
                loadErrors = store.errorsByFile()
            } else if let target {
                themesToLint = [try resolveCLITheme(target, themesDir: themesDir)]
                loadErrors = [:]
            } else {
                themesToLint = []
                loadErrors = [:]
            }
            let reports = themesToLint.map { ThemeCompiler.lint(theme: $0) }
            let allPassed = loadErrors.isEmpty && reports.allSatisfy { strict ? $0.passedStrict : $0.passed }
            if asJSON {
                var payload: [[String: Any]] = reports.map { r in
                    [
                        "id": r.themeKey,
                        "name": r.themeName,
                        "source": r.isUserTheme ? "user" : "builtin",
                        "passed": strict ? r.passedStrict : r.passed,
                        "errors": r.errorCount,
                        "warnings": r.warningCount,
                        "minInkContrast": (r.minInkContrast * 100).rounded() / 100,
                        "minMutedContrast": (r.minMutedContrast * 100).rounded() / 100,
                        "minSemanticContrast": (r.minSemanticContrast * 100).rounded() / 100,
                        "issues": r.issues.map { iss in
                            [
                                "severity": iss.severity.rawValue,
                                "token": iss.token,
                                "backdrop": iss.backdrop,
                                "ratio": (iss.ratio * 100).rounded() / 100,
                                "minimum": (iss.minimum * 100).rounded() / 100,
                                "message": iss.message,
                            ]
                        },
                    ]
                }
                for file in loadErrors.keys.sorted() {
                    if let msg = loadErrors[file] {
                        payload.append([
                            "id": file,
                            "name": file,
                            "source": "user",
                            "passed": false,
                            "errors": 1,
                            "warnings": 0,
                            "issues": [
                                [
                                    "severity": "error",
                                    "token": "file",
                                    "backdrop": "parse",
                                    "ratio": 0,
                                    "minimum": 0,
                                    "message": msg,
                                ]
                            ],
                        ])
                    }
                }
                try printJSON(["ok": allPassed, "strict": strict, "results": payload])
            } else {
                for r in reports {
                    let ok = strict ? r.passedStrict : r.passed
                    let badge = ok ? "OK  " : "FAIL"
                    print(String(format: "%@ %-18s ink=%.1f:1 muted=%.1f:1 sem=%.1f:1 (%d err, %d warn)",
                                 badge, (r.themeKey as NSString).utf8String!, r.minInkContrast, r.minMutedContrast, r.minSemanticContrast,
                                 r.errorCount, r.warningCount))
                    for iss in r.issues {
                        print("  [\(iss.severity.rawValue.uppercased())] \(iss.message)")
                    }
                }
                for file in loadErrors.keys.sorted() {
                    if let msg = loadErrors[file] {
                        print("FAIL \(file) (load/compile error)")
                        print("  [ERROR] \(msg)")
                    }
                }
            }
            exit(allPassed ? 0 : 1)
        } else if command == "calibrate" {
            var configURL = UnderlayConfig.defaultConfigURL()
            var i = 0
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--json" { continue }
                if tok == "--config" {
                    guard i < options.count else { throw PackValidationError("Missing value for --config") }
                    configURL = URL(fileURLWithPath: (options[i] as NSString).expandingTildeInPath); i += 1
                } else {
                    throw PackValidationError("Unknown calibrate option '\(tok)'")
                }
            }

            var errors: [String] = []
            var warnings: [String] = []

            var configStatus = "defaults"
            var cfg = UnderlayConfig()
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: configURL.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    configStatus = "error"
                    errors.append("Config path \(configURL.path) is a directory, not a file")
                } else {
                    do {
                        let text = try String(contentsOf: configURL, encoding: .utf8)
                        cfg = UnderlayConfig.parse(text)
                        configStatus = "loaded"
                    } catch {
                        configStatus = "error"
                        errors.append("Cannot read config \(configURL.path): \(error.localizedDescription)")
                    }
                }
            }
            let configExists = (configStatus == "loaded")
            let packsDir = UnderlayConfig.defaultPacksDirectoryURL(configURL: configURL)
            let themesDir = UnderlayConfig.defaultThemesDirectoryURL(configURL: configURL)
            let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: configURL)

            let isDarkAppearance = (UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?.lowercased() == "dark")
            let themeStore = ThemeStore(themesDirectory: themesDir)
            let defaultTheme = themeStore.resolveTheme(forKey: cfg.themeSpec.resolve(isDarkAppearance: isDarkAppearance))
            let packStore = PackStore(packsDirectory: packsDir, sentinelDirectory: configURL.deletingLastPathComponent(), theme: defaultTheme)

            if let packErr = packStore.lastErrorSummary() {
                errors.append("Pack validation error: \(packErr)")
            }
            for file in themeStore.errorsByFile().keys.sorted() {
                if let msg = themeStore.errorsByFile()[file] {
                    errors.append("Theme error (\(file)): \(msg)")
                }
            }

            // Collect all configured theme keys (light & dark branches) plus all user themes and lint them.
            var themeKeysToCheck = Set<String>()
            func absorbSpec(_ spec: ThemeSpec) {
                switch spec {
                case .fixed(let k): themeKeysToCheck.insert(k)
                case .adaptive(let l, let d): themeKeysToCheck.insert(l); themeKeysToCheck.insert(d)
                }
            }
            absorbSpec(cfg.themeSpec)
            if let b = cfg.builtInTheme { absorbSpec(b) }
            if let e = cfg.externalTheme { absorbSpec(e) }
            for spec in cfg.displayThemes.values { absorbSpec(spec) }
            for u in themeStore.userThemeList() { themeKeysToCheck.insert(u.themeKey) }

            var themeReports: [[String: Any]] = []
            for key in themeKeysToCheck.sorted() {
                if let theme = themeStore.theme(forKey: key) {
                    let lint = ThemeCompiler.lint(theme: theme)
                    themeReports.append([
                        "id": key,
                        "found": true,
                        "passed": lint.passed,
                        "errors": lint.errorCount,
                        "warnings": lint.warningCount,
                        "minInkContrast": (lint.minInkContrast * 100).rounded() / 100,
                        "minMutedContrast": (lint.minMutedContrast * 100).rounded() / 100,
                    ])
                    if !lint.passed {
                        errors.append("Theme '\(key)' failed WCAG contrast lint (\(lint.errorCount) errors)")
                    } else if lint.warningCount > 0 {
                        warnings.append("Theme '\(key)' has \(lint.warningCount) contrast warning(s)")
                    }
                } else {
                    themeReports.append(["id": key, "found": false, "passed": false, "errors": 1, "warnings": 0])
                    warnings.append("Configured theme '\(key)' not found; Underlay falls back to 'terminal'")
                }
            }

            // Enumerate live displays via CoreGraphics (headless, zero AppKit) and verify raster budgets.
            var displayCount: UInt32 = 0
            var activeIDs = [CGDirectDisplayID](repeating: 0, count: 16)
            let cgStatus = CGGetActiveDisplayList(16, &activeIDs, &displayCount)
            let liveDisplays: [CGDirectDisplayID]
            if cgStatus != .success {
                liveDisplays = []
                errors.append("Could not enumerate active displays (CGError \(cgStatus.rawValue))")
            } else if displayCount == 0 {
                liveDisplays = []
                errors.append("No active displays reported by CoreGraphics")
            } else {
                liveDisplays = Array(activeIDs.prefix(Int(displayCount)))
            }

            var displayReports: [[String: Any]] = []
            var aggregate = ResourceEstimate()
            for (idx, did) in liveDisplays.enumerated() {
                let bounds = CGDisplayBounds(did)
                let mode = CGDisplayCopyDisplayMode(did)
                let scale: Double
                if let mode, mode.width > 0 {
                    // Use mode.pixelWidth / mode.width so both dimensions stay in mode space on rotated displays.
                    scale = max(1.0, min(4.0, Double(mode.pixelWidth) / Double(mode.width)))
                } else if let mode, bounds.width > 0 {
                    scale = max(1.0, min(4.0, Double(mode.pixelWidth) / Double(bounds.width)))
                } else {
                    scale = 2.0
                }
                let isBuiltIn = CGDisplayIsBuiltin(did) != 0
                let uuidStr: String? = CGDisplayCreateUUIDFromDisplayID(did).flatMap {
                    CFUUIDCreateString(nil, $0.takeRetainedValue()) as String?
                }
                let assignment = cfg.resolveAssignment(displayUUID: uuidStr, isBuiltIn: isBuiltIn)
                let themeSpec = cfg.resolveThemeSpec(displayUUID: uuidStr, isBuiltIn: isBuiltIn)
                let themeKey = themeSpec.resolve(isDarkAppearance: isDarkAppearance)
                let resolvedTheme = themeStore.resolveTheme(forKey: themeKey)
                var report: [String: Any] = [
                    "index": idx,
                    "displayID": Int(did),
                    "uuid": uuidStr ?? "",
                    "isBuiltIn": isBuiltIn,
                    "width": Int(bounds.width.rounded()),
                    "height": Int(bounds.height.rounded()),
                    "backingScale": scale,
                    "assignment": assignment.serialized,
                    "themeSpec": themeSpec.serialized,
                    "theme": resolvedTheme.themeKey,
                ]
                if case .pack(let packID, let packMode) = assignment {
                    if packStore.pack(id: packID) == nil {
                        warnings.append("Display \(idx) assigns unknown pack '\(packID)'; Underlay falls back to '\(BuiltInPacks.defaultID)'")
                    }
                    let pack = packStore.resolvePack(for: packID, theme: resolvedTheme).pack
                    let size = PackSize(width: max(320, Double(bounds.width)), height: max(200, Double(bounds.height)))
                    // Approximate macOS menu-bar inset headlessly so visibleRect stays closer to NSScreen.visibleFrame.
                    let menuBarInset: Double = (isBuiltIn && (Int(bounds.height.rounded()) == 1117 || Int(bounds.height.rounded()) == 982)) ? 37.0 : 25.0
                    let visH = max(200, size.height - menuBarInset)
                    let vis = PackRect(x: 0, y: 0, width: size.width, height: visH)
                    do {
                        let plan = try PackCompiler.resolveLayout(pack: pack, mode: packMode, displaySize: size, visibleRect: vis, backingScale: scale)
                        aggregate = aggregate.adding(plan.resources)
                        report["resolvedPack"] = pack.id
                        report["panels"] = plan.panels.count
                        report["expandedLayers"] = plan.resources.expandedLayers
                        report["ownedRasterMB"] = (Double(plan.resources.ownedRasterBytes) / 1_048_576.0 * 100).rounded() / 100
                        report["ok"] = true
                    } catch {
                        report["ok"] = false
                        report["error"] = error.localizedDescription
                        errors.append("Display \(idx) layout failed for \(assignment.serialized): \(error.localizedDescription)")
                    }
                } else {
                    report["ok"] = true
                    report["ownedRasterMB"] = 0.0
                }
                displayReports.append(report)
            }
            let displaysMeasured = (cgStatus == .success && !liveDisplays.isEmpty)
            let aggregateOverBudget = !displaysMeasured || PackCompiler.exceedsAggregateBudget(aggregate)
            if displaysMeasured && PackCompiler.exceedsAggregateBudget(aggregate) {
                errors.append(String(
                    format: "Aggregate display budget exceeded (%.2f MiB / 48.00 MiB, %d / %d layers)",
                    Double(aggregate.ownedRasterBytes) / 1_048_576.0,
                    aggregate.expandedLayers,
                    PackCompiler.maxAggregateExpandedLayers
                ))
            }

            // Check feeds directory and known optional feed files with HardenedFeedReader.
            var feedsDirStatus = "missing"
            var dirSt = stat()
            if lstat(feedsDir.path, &dirSt) == 0 {
                if (dirSt.st_mode & S_IFMT) == S_IFLNK {
                    feedsDirStatus = "symlinkRejected"
                    errors.append("Feeds directory \(feedsDir.path) is a symlink (must be a real 0700 directory)")
                } else if (dirSt.st_mode & S_IFMT) != S_IFDIR {
                    feedsDirStatus = "notDirectory"
                    errors.append("Feeds path \(feedsDir.path) is not a directory")
                } else if dirSt.st_uid != geteuid() || (dirSt.st_mode & 0o077) != 0 {
                    feedsDirStatus = "permissionDenied"
                    errors.append("Feeds directory \(feedsDir.path) has loose permissions (fix: chmod 700 \(feedsDir.path))")
                } else {
                    feedsDirStatus = "ok"
                }
            }
            let knownFeeds = [
                DarwinAgentEventFeedProbe.feedFilename,
                "ai-quotas.json",
                DarwinDevPulseFeedProbe.feedFilename,
                "net-rtt.json",
            ]
            var feedReports: [[String: Any]] = []
            for fname in knownFeeds {
                let res = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: fname)
                let status: String
                switch res {
                case .data(let d, _):
                    status = "live"
                    feedReports.append(["file": fname, "status": status, "bytes": d.count])
                case .unchanged:
                    status = "live"
                    feedReports.append(["file": fname, "status": status])
                case .missing:
                    status = "missing"
                    feedReports.append(["file": fname, "status": status])
                case .permissionDenied(let reason):
                    status = "permissionDenied"
                    feedReports.append(["file": fname, "status": status, "reason": reason])
                    if feedsDirStatus == "ok" {
                        if reason.lowercased().contains("writable") {
                            errors.append("Feed \(fname) rejected: \(reason) (fix: chmod 600 \(feedsDir.appendingPathComponent(fname).path))")
                        } else {
                            errors.append("Feed \(fname) rejected: \(reason) (replace with an owner-only regular file)")
                        }
                    }
                case .tooLarge:
                    status = "tooLarge"
                    feedReports.append(["file": fname, "status": status, "reason": "exceeds 64 KiB cap"])
                    errors.append("Feed \(fname) exceeds 64 KiB limit")
                case .ioError(let code):
                    status = "ioError"
                    let reason = String(cString: strerror(code))
                    feedReports.append(["file": fname, "status": status, "reason": reason])
                    warnings.append("Feed \(fname) I/O error: \(reason)")
                }
            }

            // Check hardware & cadence recommendations.
            let cores = ProcessInfo.processInfo.processorCount
            let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
            var onBattery = false
            if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
               let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
                onBattery = (src as String) == kIOPSBatteryPowerValue
            }
            let recommendedAcMs = 2000
            let recommendedBatteryMs = 3000
            if cfg.intervalAcMs < 1000 {
                warnings.append("interval_ac_ms=\(cfg.intervalAcMs) is aggressive; recommended >= 1000 ms (default 2000 ms)")
            }
            if cfg.intervalBatteryMs < 3000 {
                warnings.append("interval_battery_ms=\(cfg.intervalBatteryMs) is aggressive on battery; recommended >= 3000 ms")
            }

            let ok = errors.isEmpty
            if asJSON {
                try printJSON([
                    "ok": ok,
                    "config": [
                        "path": configURL.path,
                        "status": configStatus,
                        "exists": configExists,
                        "appearance": isDarkAppearance ? "dark" : "light",
                        "theme": cfg.themeSpec.serialized,
                        "quietMode": cfg.quietMode,
                        "peekHotkey": cfg.peekHotkey?.serialized ?? "off",
                        "menubarFormat": cfg.menubarFormat?.rawTemplate ?? "off",
                        "intervalAcMs": cfg.intervalAcMs,
                        "intervalBatteryMs": cfg.intervalBatteryMs,
                    ],
                    "hardware": [
                        "logicalCores": cores,
                        "onBattery": onBattery,
                        "lowPowerMode": lpm,
                        "recommendedIntervalAcMs": recommendedAcMs,
                        "recommendedIntervalBatteryMs": recommendedBatteryMs,
                    ],
                    "displays": displayReports,
                    "aggregateBudget": [
                        "measured": displaysMeasured,
                        "ownedRasterMB": (Double(aggregate.ownedRasterBytes) / 1_048_576.0 * 100).rounded() / 100,
                        "maxRasterMB": Double(PackCompiler.maxAggregateRasterBytes) / 1_048_576.0,
                        "expandedLayers": aggregate.expandedLayers,
                        "maxLayers": PackCompiler.maxAggregateExpandedLayers,
                        "withinBudget": !aggregateOverBudget,
                    ],
                    "themes": themeReports,
                    "feeds": [
                        "directory": feedsDir.path,
                        "directoryStatus": feedsDirStatus,
                        "files": feedReports,
                    ],
                    "errors": errors,
                    "warnings": warnings,
                ])
            } else {
                print("Underlay Calibrate")
                print("  Config:   \(configURL.path) (\(configStatus))")
                print("  Theme:    \(cfg.themeSpec.serialized) (\(isDarkAppearance ? "dark" : "light") appearance)  Quiet=\(cfg.quietMode ? "on" : "off")  Peek=\(cfg.peekHotkey?.serialized ?? "off")  MenuBar=\(cfg.menubarFormat?.rawTemplate ?? "off")")
                print("  Cadence:  AC \(cfg.intervalAcMs)ms (rec \(recommendedAcMs)ms)  Battery \(cfg.intervalBatteryMs)ms (rec \(recommendedBatteryMs)ms)  Cores=\(cores)  Power=\(onBattery ? "battery" : "AC")\(lpm ? " (LPM)" : "")")
                print(String(format: "  Displays: %d active  Aggregate %.2f / 48.00 MiB raster  %d / %d layers (excludes Dock inset)",
                             displayReports.count,
                             Double(aggregate.ownedRasterBytes) / 1_048_576.0,
                             aggregate.expandedLayers,
                             PackCompiler.maxAggregateExpandedLayers))
                for d in displayReports {
                    let kind = (d["isBuiltIn"] as? Bool == true) ? "built-in" : "external"
                    let w = d["width"] as? Int ?? 0
                    let h = d["height"] as? Int ?? 0
                    let sc = d["backingScale"] as? Double ?? 2.0
                    let assign = d["assignment"] as? String ?? "off"
                    let th = d["theme"] as? String ?? "terminal"
                    let specStr = d["themeSpec"] as? String ?? th
                    let themeDesc = (specStr != th) ? "\(th) [\(specStr)]" : th
                    let mb = d["ownedRasterMB"] as? Double ?? 0
                    print(String(format: "    [%d] %@ %dx%d @%.0fx  %@  theme=%@  %.2f MiB",
                                 d["index"] as? Int ?? 0, kind, w, h, sc, assign, themeDesc, mb))
                }
                print("  Feeds:    \(feedsDir.path) (\(feedsDirStatus))")
                for f in feedReports {
                    print("    \(f["file"]!): \(f["status"]!)")
                }
                if !warnings.isEmpty {
                    print("  Warnings:")
                    for w in warnings { print("    [WARN] \(w)") }
                }
                if !errors.isEmpty {
                    print("  Errors:")
                    for e in errors { print("    [ERR]  \(e)") }
                }
                print(ok ? "Result: OK" : "Result: FAILED (\(errors.count) error(s))")
            }
            exit(ok ? 0 : 1)
        } else if command == "simulate" {
            guard let target = options.first, !target.hasPrefix("--") else {
                throw PackValidationError("Expected simulate <path|builtin:id> [metric=value ...] [--mode full|compact] [--theme ID]")
            }
            var simMode = PackMode.full
            var simTheme: PackTheme? = nil
            var overrides: [MetricID: MetricValue] = [
                .cpuTotal: .number(0.24), .cpuUser: .number(0.18), .cpuSystem: .number(0.06),
                .cpuCoreCount: .number(16), .cpuBusyCores: .number(3.84),
                .memoryUsedFraction: .number(0.68), .memoryAppBytes: .number(21.4 * 1_073_741_824),
                .memoryWiredBytes: .number(8.6 * 1_073_741_824), .memoryCompressedBytes: .number(13.8 * 1_073_741_824),
                .memorySwapUsedBytes: .number(2.1 * 1_073_741_824), .networkRxRate: .number(420 * 1024),
                .networkTxRate: .number(115 * 1024), .networkInterface: .string("en0"),
                .hostLoad1m: .number(2.15), .hostUptimeSec: .number(185_400), .memoryPressure: .state("NORMAL"),
                .procRunawayCount: .number(0), .procWakeupsTotal: .number(184),
                .procSentinelState: .state("NOMINAL"), .procDeniedCount: .number(18),
                .powerBatteryFraction: .number(0.72), .powerBatteryHealth: .number(0.95),
                .powerCycleCount: .number(112), .powerTimeRemainingSec: .number(15_300),
                .powerWatts: .number(-14.8), .powerSystemWatts: .number(14.8), .powerAdapterWatts: .number(0),
                .powerSleepLockCount: .number(1), .powerSource: .state("BATTERY"),
                .powerChargeState: .state("DISCHARGING"), .powerThermalState: .state("NOMINAL"),
                .powerLowPowerMode: .state("OFF"),
                .diskReadRate: .number(84.2 * 1_048_576), .diskWriteRate: .number(31.5 * 1_048_576),
                .diskReadIops: .number(1_420), .diskWriteIops: .number(680), .diskIops: .number(2_100),
                .diskTotalBytes: .number(1_000 * 1_073_741_824), .diskUsedBytes: .number(570 * 1_073_741_824),
                .diskNonPurgeableUsedBytes: .number(542 * 1_073_741_824), .diskFreeBytes: .number(430 * 1_073_741_824),
                .diskPurgeableBytes: .number(28 * 1_073_741_824), .diskAvailableBytes: .number(458 * 1_073_741_824),
                .diskUsedFraction: .number(0.57), .diskFreeFraction: .number(0.43), .diskAvailableFraction: .number(0.458),
                .diskVolumeName: .string("Macintosh HD"), .diskHeadroomState: .state("NOMINAL"),
                .aiQuotaState: .state("NOMINAL"), .aiMaxUsedFraction: .number(0.72), .aiMaxPaceDelta: .number(0.18),
                .aiHotCount: .number(1), .aiProviderCount: .number(4), .aiTopProvider: .string("Claude Max"),
                .aiTodayCostUsd: .number(7.85), .aiTodayTokens: .number(4_100_000), .aiCacheHitFraction: .number(0.82),
                .aiFeedAgeSec: .number(24),
                .netLinkState: .state("ONLINE"), .netTunnelMode: .state("TUNNEL"),
                .netHardwareKind: .string("Wi-Fi"), .netVpnInterface: .string("utun4 Tailscale"),
                .netVpnCount: .number(1), .netDnsPrimary: .string("1.1.1.1"), .netDnsCount: .number(2),
                .netGateway: .string("192.168.1.1"), .netMtu: .number(1500), .netLinkSpeedMbps: .number(1000),
                .netErrorsPerSec: .number(0), .netSessionRxBytes: .number(1_450_000_000), .netSessionTxBytes: .number(280_000_000),
                .netRttMs: .number(14.2), .netJitterMs: .number(1.8), .netLossFraction: .number(0),
                .netRttTarget: .string("1.1.1.1"),
                .procAgentState: .state("ACTIVE"), .procAgentCount: .number(3), .procAgentActiveCount: .number(2),
                .procAgentWaitingCount: .number(1), .procAgentStalledCount: .number(0),
                .procAgentBusyCores: .number(1.4), .procAgentMemBytes: .number(1_280_000_000),
                .devBuildState: .state("BUILDING"), .devBuildCount: .number(4), .devBuildBusyCores: .number(2.8),
                .devContainerRuntime: .string("OrbStack"), .devContainerCount: .number(3),
                .devContainerMemBytes: .number(1_181_116_006), .devWorktreeCount: .number(4), .devDirtyWorktreeCount: .number(2),
                .netListenerState: .state("LOCAL"), .netListenerCount: .number(5),
                .netLanExposedCount: .number(0), .netListenerClients: .number(7),
                .netEgressState: .state("NOMINAL"), .netEgressFlowCount: .number(12),
                .netEgressEndpointCount: .number(6), .netEgressRegionCount: .number(3), .netEgressAnomalyCount: .number(0),
            ]
            var i = 1
            while i < options.count {
                let tok = options[i]; i += 1
                if tok == "--mode" {
                    guard i < options.count, let m = PackMode(rawValue: options[i]) else { throw PackValidationError("Invalid --mode") }
                    simMode = m; i += 1
                } else if tok == "--theme" {
                    guard i < options.count else { throw PackValidationError("Missing value for --theme") }
                    simTheme = try resolveCLITheme(options[i]); i += 1
                } else if tok.contains("=") {
                    let kv = tok.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2, let m = MetricID(rawValue: String(kv[0])) else { throw PackValidationError("Invalid override '\(tok)'") }
                    let v = String(kv[1])
                    if m.kind == .state { overrides[m] = .state(v.uppercased()) }
                    else if m.kind == .string { overrides[m] = .string(v) }
                    else if let num = Double(v), num.isFinite { overrides[m] = .number(num) }
                    else { throw PackValidationError("Expected numeric value for \(m.rawValue)") }
                } else {
                    throw PackValidationError("Unknown simulate option '\(tok)'")
                }
            }
            let pack = try PackCompiler.compileTarget(target, theme: simTheme)
            let fixture = PackCompiler.standardDisplayFixtures[0]
            let plan = try PackCompiler.resolveLayout(pack: pack, mode: simMode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
            let eval = RuleEvaluator().evaluate(rules: pack.rules) { overrides[$0] ?? .unavailable }
            print("Pack \(pack.id) [\(simMode.rawValue)] panels=\(plan.panels.count)")
            for placed in plan.panels {
                let eff = eval.effectivePanel(placed.panel)
                let changed = eff != placed.panel ? " [RULE ACTIVE chrome=\(eff.chrome.rawValue)]" : ""
                print("  panel \(placed.panel.id)\(changed):")
                for pw in placed.widgets {
                    if let tmpl = pw.widget.template {
                        print("    text: \(tmpl.render { overrides[$0] ?? .unavailable })")
                    } else if pw.widget.kind == .atlas {
                        print("    atlas[\(pw.widget.bind.first?.rawValue ?? "net.egressFlows")]: world dot-matrix (\(Int(pw.rect.width))x\(Int(pw.rect.height))pt)")
                    } else if pw.widget.kind == .table, let colID = pw.widget.bind.first?.collectionID {
                        let cols = pw.widget.tableColumns ?? TableProjector.defaultColumns(for: colID, availableWidthPt: pw.rect.width)
                        let desc = cols.map { "\($0.label)(\($0.kind.rawValue))" }.joined(separator: " | ")
                        print("    table[\(colID.rawValue)]: \(desc)")
                    }
                }
            }
        } else {
            var targetPath: String? = nil
            var valTheme: PackTheme? = nil
            var allAspects = false
            var idx = 0
            while idx < options.count {
                let tok = options[idx]; idx += 1
                if tok == "--json" { continue }
                if tok == "--all-aspects" { allAspects = true; continue }
                if tok == "--theme" {
                    guard idx < options.count else { throw PackValidationError("Missing value for --theme") }
                    valTheme = try resolveCLITheme(options[idx]); idx += 1; continue
                }
                if tok.hasPrefix("--") || targetPath != nil {
                    throw PackValidationError("Expected validate-pack <path|builtin:id> [--theme ID] [--all-aspects] [--json]")
                }
                targetPath = tok
            }
            guard let path = targetPath else { throw PackValidationError("Expected validate-pack <path|builtin:id> [--theme ID] [--all-aspects] [--json]") }
            let pack = try PackCompiler.compileTarget(path, theme: valTheme)
            let fixtures = allAspects ? PackCompiler.standardDisplayFixtures : Array(PackCompiler.standardDisplayFixtures.prefix(1))
            var results: [[String: Any]] = []
            for fixture in fixtures { for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                results.append(["fixture": fixture.name, "mode": mode.rawValue, "warnings": plan.warnings, "expandedLayers": plan.resources.expandedLayers, "plotTexels": plan.resources.plotTexels, "shapeAreaPx": plan.resources.shapeAreaPx, "ownedRasterBytes": plan.resources.ownedRasterBytes])
            } }
            if asJSON {
                try printJSON(["id": pack.id, "results": results])
            } else {
                for r in results {
                    let warns = (r["warnings"] as? [String]) ?? []
                    let warnText = warns.isEmpty ? "ok" : "warnings: " + warns.joined(separator: "; ")
                    print("\(pack.id) [\(r["fixture"]!)/\(r["mode"]!)] layers=\(r["expandedLayers"]!) texels=\(r["plotTexels"]!) shapePx=\(r["shapeAreaPx"]!) raster=\(formatBytes(Double(r["ownedRasterBytes"] as? Int ?? 0))) (\(warnText))")
                }
            }
        }
        exit(0)
    } catch {
        if asJSON { try? printJSON(["error": error.localizedDescription]) } else { fputs("\(error.localizedDescription)\n", stderr) }
        exit(1)
    }
}
enum Mode { case once, watch, bench }
var mode = Mode.once, interval: UInt64?, count = 0, iterations = 1000, json = false
var args = Array(CommandLine.arguments.dropFirst()), index = 0
func fail(_ message: String) -> Never { fputs("\(message)\n\(usage)\n", stderr); exit(2) }
while index < args.count {
    let arg = args[index]; index += 1
    switch arg {
    case "--help": print(usage); exit(0)
    case "--once": mode = .once
    case "--watch": mode = .watch
    case "--bench": mode = .bench
    case "--json": json = true
    case "--interval-ms", "--count", "--iterations":
        guard index < args.count, let value = Int(args[index]), value >= 0 else { fail("Invalid value for \(arg)") }
        index += 1
        if arg == "--interval-ms" { guard value > 0, value <= Int(UInt32.max / 1000) else { fail("Invalid interval") }; interval = UInt64(value) }
        else if arg == "--count" { count = value }
        else { guard value > 0 else { fail("Iterations must be positive") }; iterations = value }
    default: fail("Unknown argument: \(arg)")
    }
}
let effectiveIntervalMs = interval ?? (mode == .watch ? 2000 : 500)
let cliFeedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: UnderlayConfig.defaultConfigURL())
let cliTb = DarwinProcessProbe.timebase()
let cliGap = max(60.0, Double(effectiveIntervalMs) / 1000.0 * 2.5)
let cliProcSampler = ProcessSampler(probe: DarwinProcessProbe(), timebaseNumer: cliTb.numer, timebaseDenom: cliTb.denom, maxSampleGapSeconds: cliGap, topLimit: 16)
let engine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: cliFeedsDir), maxSampleGapSeconds: cliGap, processSampler: cliProcSampler)
func now() -> UInt64 { DarwinSystemProbe.monotonicContinuousNanoseconds() }
func pause(_ ms: UInt64) { usleep(useconds_t(ms * 1000)) }
func output(_ snapshot: TelemetrySnapshot) {
    if json {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(snapshot)
            print(String(decoding: data, as: UTF8.self))
        } catch {
            fputs("Unable to encode snapshot: \(error)\n", stderr)
            exit(1)
        }
    } else {
        let q = snapshot.quantized
        var line = "CPU \(q.cpuPercent)%  Memory \(q.memoryPercent)% (\(q.memoryPressure.label))  \(q.networkInterface) ↓\(q.rxKBPerSec) ↑\(q.txKBPerSec) KiB/s"
        if let p = snapshot.power, p.status.freshness != .unavailable {
            var bits: [String] = [p.source.label]
            if let f = p.batteryFraction { bits.append("\(Int((f * 100).rounded()))%") }
            if let w = p.batteryWatts { bits.append(formatSignedWatts(w)) }
            else if let sw = p.systemWatts { bits.append(formatWatts(sw)) }
            if let eta = p.timeRemainingSeconds { bits.append(formatDuration(eta)) }
            bits.append("Therm \(p.thermalLevel.label)")
            bits.append(p.assertionsAvailable ? "\(p.totalSleepAssertionCount) locks" : "locks n/a")
            line += "  Power \(bits.joined(separator: " "))"
        }
        if let d = snapshot.storage, d.status.freshness != .unavailable {
            var bits: [String] = []
            if d.ioAvailable && !d.isIOBaseline {
                bits.append("R \(formatRate(d.readBytesPerSec)) W \(formatRate(d.writeBytesPerSec)) (\(formatPerSec(d.totalIOPS)))")
            }
            if d.spaceAvailable {
                let purgeText = d.purgeableBytes.map { " +\(formatBytes(Double($0))) purge" } ?? ""
                let headText = d.headroom.map { " \($0.label)" } ?? ""
                bits.append("\(d.volumeName) \(formatBytes(Double(d.freeBytes))) free\(purgeText)\(headText)")
            }
            if !bits.isEmpty {
                line += "  Disk \(bits.joined(separator: " · "))"
            }
        }
        if let ai = snapshot.aiQuotas, ai.status.freshness == .live || ai.status.freshness == .stale {
            var bits: [String] = [ai.burnState.label]
            if let top = ai.topProviderName {
                if let used = ai.topProviderUsedFraction {
                    bits.append("\(top) \(Int((used * 100).rounded()))%")
                } else {
                    bits.append(top)
                }
            }
            if let cost = ai.todayCostUsd { bits.append(formatUSD(cost)) }
            line += "  AI \(bits.joined(separator: " "))"
        }
        if let nr = snapshot.networkRoute, nr.status.freshness != .unavailable {
            var bits: [String] = [nr.hardwareKind, nr.linkState.label, nr.tunnelMode.label]
            if let vpn = nr.vpnInterface { bits.append(vpn) }
            if let dns = nr.primaryDns { bits.append("DNS \(dns)") }
            if nr.linkState != .offline, nr.rttFreshness == .live, let ms = nr.rttMs { bits.append("RTT \(formatMilliseconds(ms))") }
            line += "  Route \(bits.joined(separator: " · "))"
        }
        if let ag = snapshot.codingAgents, ag.status.freshness == .live || ag.status.freshness == .stale {
            line += "  Agents \(ag.totalAgentCount) (\(ag.fleetState.label))"
        }
        if let dp = snapshot.devPulse, dp.status.freshness == .live || dp.status.freshness == .stale {
            line += "  Dev \(dp.buildState.label) (\(dp.totalBuildJobs) jobs)"
        }
        if let lp = snapshot.devPorts, lp.status.freshness == .live || lp.status.freshness == .stale {
            let trunc = lp.truncated ? " partial" : ""
            line += "  Ports \(lp.totalListenerCount) (\(lp.lanExposedCount) LAN)\(trunc)"
        }
        if let ea = snapshot.egressAtlas, ea.status.freshness == .live || ea.status.freshness == .stale {
            let trunc = ea.truncated ? " partial" : ""
            line += "  Atlas \(ea.totalFlowCount) flows (\(ea.uniqueEndpointCount) IPs, \(ea.regionCount) reg, \(ea.state.label))\(trunc)"
        }
        print(line)
    }
    fflush(stdout)
}
let cliFastCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .networkRoute]
let cliWatchCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .networkRoute, .codingAgents, .devPulse, .devPorts, .egressAtlas]
let cliFullCaps: SampleCapabilities = [.coreFast, .perCore, .network, .power, .storage, .storagePurgeable, .aiQuotas, .networkRoute, .codingAgents, .devPulse, .devPorts, .egressAtlas]
switch mode {
case .once:
    _ = engine.sample(at: now(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: cliWatchCaps); pause(effectiveIntervalMs); output(engine.sample(at: now(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: cliFullCaps))
case .watch:
    _ = engine.sample(at: now(), wallUnixSeconds: Date().timeIntervalSince1970, capabilities: cliWatchCaps)
    var emitted = 0
    var lastPurgeNs: UInt64 = 0
    while count == 0 || emitted < count {
        pause(effectiveIntervalMs)
        let t = now()
        let needPurge = (lastPurgeNs == 0 || (t > lastPurgeNs && t - lastPurgeNs >= 30_000_000_000))
        if needPurge { lastPurgeNs = t }
        output(engine.sample(at: t, wallUnixSeconds: Date().timeIntervalSince1970, capabilities: needPurge ? cliFullCaps : cliWatchCaps))
        emitted += 1
    }
case .bench:
    var durations = [Double](); durations.reserveCapacity(iterations)
    for _ in 0..<iterations { let start = now(); _ = engine.sample(at: start, capabilities: cliFastCaps); durations.append(Double(now() - start) / 1000) }
    durations.sort()
    let average = durations.reduce(0, +) / Double(iterations)
    print(String(format: "avg %.2f µs  p95 %.2f µs (%d samples)", average, durations[Int(ceil(Double(iterations) * 0.95)) - 1], iterations))
}
