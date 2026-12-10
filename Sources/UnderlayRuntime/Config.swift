import Darwin
import Dispatch
import Foundation

public enum DisplayAssignment: Equatable, Codable, Sendable {
    case off
    case pack(id: String, mode: PackMode)

    public var serialized: String {
        switch self {
        case .off: return "off"
        case .pack(let id, let mode): return "\(id):\(mode.rawValue)"
        }
    }

    public static func parse(_ raw: String) -> DisplayAssignment? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "off": return .off
        case "horizon": return .pack(id: "overview", mode: .compact)
        case "canvas": return .pack(id: "overview", mode: .full)
        default:
            let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let mode = PackMode(rawValue: String(parts[1])) else { return nil }
            let id = String(parts[0])
            guard (1...48).contains(id.count),
                  id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
            return .pack(id: id, mode: mode)
        }
    }
}

public enum AIQuotasDisplayMode: String, CaseIterable, Equatable, Codable, Sendable {
    case used
    case remaining

    public static func parse(_ raw: String) -> AIQuotasDisplayMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "used": return .used
        case "remaining", "left": return .remaining
        default: return nil
        }
    }
}

public struct UnderlayConfig: Equatable, Codable, Sendable {
    public var intervalAcMs: Int
    public var intervalBatteryMs: Int
    public var pauseOnLowPower: Bool
    public var hideInScreenCapture: Bool
    public var quietMode: Bool
    public var peekHotkey: PeekHotkeySpec?
    public var aiQuotasDisplay: AIQuotasDisplayMode
    public var theme: PackThemeID
    public var builtInAssignment: DisplayAssignment
    public var externalAssignment: DisplayAssignment
    public var displayAssignments: [String: DisplayAssignment]

    public init(
        intervalAcMs: Int = 2_000,
        intervalBatteryMs: Int = 3_000,
        pauseOnLowPower: Bool = true,
        hideInScreenCapture: Bool = false,
        quietMode: Bool = true,
        peekHotkey: PeekHotkeySpec? = .defaultHotkey,
        aiQuotasDisplay: AIQuotasDisplayMode = .used,
        theme: PackThemeID = .terminal,
        builtInAssignment: DisplayAssignment = .pack(id: BuiltInPacks.defaultID, mode: .full),
        externalAssignment: DisplayAssignment = .pack(id: BuiltInPacks.defaultID, mode: .full),
        displayAssignments: [String: DisplayAssignment] = [:]
    ) {
        self.intervalAcMs = min(60_000, max(500, intervalAcMs))
        self.intervalBatteryMs = min(120_000, max(2_000, intervalBatteryMs))
        self.pauseOnLowPower = pauseOnLowPower
        self.hideInScreenCapture = hideInScreenCapture
        self.quietMode = quietMode
        self.peekHotkey = peekHotkey
        self.aiQuotasDisplay = aiQuotasDisplay
        self.theme = theme
        self.builtInAssignment = builtInAssignment
        self.externalAssignment = externalAssignment
        self.displayAssignments = [:]
        for key in displayAssignments.keys.sorted() {
            self.displayAssignments[Self.normalize(key)] = displayAssignments[key]
        }
    }

    private static func normalize(_ uuid: String) -> String {
        uuid.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    public static func defaultConfigURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let path = environment["UNDERLAY_CONFIG"], !path.isEmpty {
            if path.hasPrefix("~/") {
                return homeDirectory.appendingPathComponent(String(path.dropFirst(2)))
            }
            return URL(fileURLWithPath: path)
        }
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? homeDirectory.appendingPathComponent(".config", isDirectory: true)
        return base.appendingPathComponent("underlay/config")
    }

    public static func defaultPacksDirectoryURL(configURL: URL) -> URL {
        configURL.deletingLastPathComponent().appendingPathComponent("packs", isDirectory: true)
    }

    public static func defaultFeedsDirectoryURL(
        configURL: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let explicit = environment["UNDERLAY_FEEDS_DIR"], !explicit.isEmpty {
            if explicit.hasPrefix("~/") {
                return homeDirectory.appendingPathComponent(String(explicit.dropFirst(2)), isDirectory: true)
            }
            return URL(fileURLWithPath: explicit, isDirectory: true)
        }
        return configURL.deletingLastPathComponent().appendingPathComponent("feeds", isDirectory: true)
    }

    public static func parse(_ text: String) -> UnderlayConfig {
        var config = UnderlayConfig()
        for line in text.components(separatedBy: .newlines) {
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let parts = content.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch key {
            case "interval_ac_ms":
                if let number = Int(value) { config.intervalAcMs = min(60_000, max(500, number)) }
            case "interval_battery_ms":
                if let number = Int(value) { config.intervalBatteryMs = min(120_000, max(2_000, number)) }
            case "pause_on_low_power":
                if let boolean = parseBool(value) { config.pauseOnLowPower = boolean }
            case "hide_in_screen_capture":
                if let boolean = parseBool(value) { config.hideInScreenCapture = boolean }
            case "quiet_mode":
                if let boolean = parseBool(value) { config.quietMode = boolean }
            case "peek_hotkey":
                if let parsed = PeekHotkeySpec.parse(value) {
                    switch parsed {
                    case .disabled: config.peekHotkey = nil
                    case .hotkey(let spec): config.peekHotkey = spec
                    }
                }
            case "ai_quotas_display":
                if let mode = AIQuotasDisplayMode.parse(value) { config.aiQuotasDisplay = mode }
            case "theme":
                if let parsedTheme = PackThemeID.parse(value) { config.theme = parsedTheme }
            case "display.built-in", "layout.built-in":
                if let assignment = DisplayAssignment.parse(value) { config.builtInAssignment = assignment }
            case "display.external", "layout.external":
                if let assignment = DisplayAssignment.parse(value) { config.externalAssignment = assignment }
            default:
                if key.hasPrefix("display."), let assignment = DisplayAssignment.parse(value) {
                    let uuid = normalize(String(key.dropFirst("display.".count)))
                    if !uuid.isEmpty { config.displayAssignments[uuid] = assignment }
                } else if key.hasPrefix("layout."), let assignment = DisplayAssignment.parse(value) {
                    let uuid = normalize(String(key.dropFirst("layout.".count)))
                    if !uuid.isEmpty { config.displayAssignments[uuid] = assignment }
                }
            }
        }
        return config
    }

    private static func parseBool(_ value: String) -> Bool? {
        switch value {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }

    public func serialize() -> String {
        var lines = [
            "# Underlay configuration",
            "interval_ac_ms = \(intervalAcMs)",
            "interval_battery_ms = \(intervalBatteryMs)",
            "pause_on_low_power = \(pauseOnLowPower)",
            "hide_in_screen_capture = \(hideInScreenCapture)",
            "quiet_mode = \(quietMode)",
            "peek_hotkey = \(peekHotkey?.serialized ?? "off")",
            "ai_quotas_display = \(aiQuotasDisplay.rawValue)",
            "theme = \(theme.rawValue)",
            "display.built-in = \(builtInAssignment.serialized)",
            "display.external = \(externalAssignment.serialized)",
        ]
        for key in displayAssignments.keys.sorted() {
            if let assignment = displayAssignments[key] {
                lines.append("display.\(key) = \(assignment.serialized)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func load(from url: URL) -> UnderlayConfig {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return UnderlayConfig() }
        return parse(text)
    }

    public func saveAtomically(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".underlay-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Data(serialize().utf8).write(to: temporary, options: .withoutOverwriting)
        guard rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func resolveAssignment(displayUUID: String?, isBuiltIn: Bool) -> DisplayAssignment {
        if let uuid = displayUUID, let assignment = displayAssignments[Self.normalize(uuid)] { return assignment }
        return isBuiltIn ? builtInAssignment : externalAssignment
    }

    public mutating func setAssignment(_ assignment: DisplayAssignment, forDisplayUUID uuid: String) {
        displayAssignments[Self.normalize(uuid)] = assignment
    }
}

public final class ConfigDirectoryWatcher {
    private let configURL: URL
    private let debounceInterval: TimeInterval
    private let onChange: (UnderlayConfig) -> Void
    private let queue = DispatchQueue(label: "UnderlayRuntime.ConfigDirectoryWatcher")
    private let lock = NSLock()
    private var source: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?
    private var lastDeliveredConfig: UnderlayConfig

    public init(configURL: URL, debounceInterval: TimeInterval = 0.15, onChange: @escaping (UnderlayConfig) -> Void) {
        self.configURL = configURL
        self.debounceInterval = debounceInterval
        self.onChange = onChange
        self.lastDeliveredConfig = UnderlayConfig.load(from: configURL)
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        let fd = open(configURL.deletingLastPathComponent().path, O_EVTONLY)
        guard fd >= 0 else { return }
        lastDeliveredConfig = UnderlayConfig.load(from: configURL)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib], queue: queue)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    private func scheduleReload() {
        lock.lock()
        defer { lock.unlock() }
        guard source != nil else { return }
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.reload() }
        debounce = item
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }

    private func reload() {
        lock.lock()
        guard source != nil else { lock.unlock(); return }
        let config = UnderlayConfig.load(from: configURL)
        guard config != lastDeliveredConfig else { lock.unlock(); return }
        lastDeliveredConfig = config
        lock.unlock()
        onChange(config)
    }

    public func stop() {
        lock.lock()
        debounce?.cancel()
        debounce = nil
        let oldSource = source
        source = nil
        lock.unlock()
        oldSource?.cancel()
    }

    deinit { stop() }
}
