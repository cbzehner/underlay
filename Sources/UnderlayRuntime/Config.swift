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

public enum ThemeSpec: Equatable, Hashable, Codable, Sendable {
    case fixed(String)
    case adaptive(light: String, dark: String)

    public static let `default`: ThemeSpec = .fixed(PackThemeID.terminal.rawValue)

    public var serialized: String {
        switch self {
        case .fixed(let id): return id
        case .adaptive(let light, let dark): return "light:\(light),dark:\(dark)"
        }
    }

    public var isAdaptive: Bool {
        if case .adaptive = self { return true }
        return false
    }

    public func resolve(isDarkAppearance: Bool) -> String {
        switch self {
        case .fixed(let id): return id
        case .adaptive(let light, let dark): return isDarkAppearance ? dark : light
        }
    }

    public static func isValidThemeKey(_ key: String) -> Bool {
        (1...48).contains(key.count)
            && key.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    public static func parse(_ raw: String) -> ThemeSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(",") || trimmed.contains(":") {
            let segments = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            guard segments.count == 2 else { return nil }
            var light: String?
            var dark: String?
            for seg in segments {
                let kv = seg.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2 else { return nil }
                let k = kv[0].trimmingCharacters(in: .whitespaces)
                let v = kv[1].trimmingCharacters(in: .whitespaces)
                guard isValidThemeKey(v) else { return nil }
                if k == "light" {
                    guard light == nil else { return nil }
                    light = v
                } else if k == "dark" {
                    guard dark == nil else { return nil }
                    dark = v
                } else {
                    return nil
                }
            }
            guard let light, let dark else { return nil }
            return .adaptive(light: light, dark: dark)
        }
        guard isValidThemeKey(trimmed) else { return nil }
        return .fixed(trimmed)
    }
}

public struct UnderlayConfig: Equatable, Codable, Sendable {
    public var intervalAcMs: Int
    public var intervalBatteryMs: Int
    public var pauseOnLowPower: Bool
    public var hideInScreenCapture: Bool
    public var quietMode: Bool
    public var peekHotkey: PeekHotkeySpec?
    public var menubarFormat: MenuBarFormatSpec?
    public var aiQuotasDisplay: AIQuotasDisplayMode
    public var themeSpec: ThemeSpec
    public var builtInTheme: ThemeSpec?
    public var externalTheme: ThemeSpec?
    public var displayThemes: [String: ThemeSpec]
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
        menubarFormat: MenuBarFormatSpec? = nil,
        aiQuotasDisplay: AIQuotasDisplayMode = .used,
        themeSpec: ThemeSpec = .default,
        builtInTheme: ThemeSpec? = nil,
        externalTheme: ThemeSpec? = nil,
        displayThemes: [String: ThemeSpec] = [:],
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
        self.menubarFormat = menubarFormat
        self.aiQuotasDisplay = aiQuotasDisplay
        self.themeSpec = themeSpec
        self.builtInTheme = builtInTheme
        self.externalTheme = externalTheme
        self.displayThemes = [:]
        for key in displayThemes.keys.sorted() {
            self.displayThemes[Self.normalize(key)] = displayThemes[key]
        }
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

    public static func defaultThemesDirectoryURL(configURL: URL) -> URL {
        configURL.deletingLastPathComponent().appendingPathComponent("themes", isDirectory: true)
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
            let rawValue = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.lowercased()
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
            case "menubar_format":
                if value == "off" || value == "none" || value == "false" || rawValue.isEmpty {
                    config.menubarFormat = nil
                } else if let parsed = MenuBarFormatSpec.parse(rawValue) {
                    config.menubarFormat = parsed
                }
            case "ai_quotas_display":
                if let mode = AIQuotasDisplayMode.parse(value) { config.aiQuotasDisplay = mode }
            case "theme":
                if let parsedTheme = ThemeSpec.parse(value) { config.themeSpec = parsedTheme }
            case "theme.built-in":
                if let parsedTheme = ThemeSpec.parse(value) { config.builtInTheme = parsedTheme }
            case "theme.external":
                if let parsedTheme = ThemeSpec.parse(value) { config.externalTheme = parsedTheme }
            case "display.built-in", "layout.built-in":
                if let assignment = DisplayAssignment.parse(value) { config.builtInAssignment = assignment }
            case "display.external", "layout.external":
                if let assignment = DisplayAssignment.parse(value) { config.externalAssignment = assignment }
            default:
                if key.hasPrefix("theme."), let parsedTheme = ThemeSpec.parse(value) {
                    let uuid = normalize(String(key.dropFirst("theme.".count)))
                    if !uuid.isEmpty { config.displayThemes[uuid] = parsedTheme }
                } else if key.hasPrefix("display."), let assignment = DisplayAssignment.parse(value) {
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
            "menubar_format = \(menubarFormat?.rawTemplate ?? "off")",
            "ai_quotas_display = \(aiQuotasDisplay.rawValue)",
            "theme = \(themeSpec.serialized)",
        ]
        if let builtInTheme {
            lines.append("theme.built-in = \(builtInTheme.serialized)")
        }
        if let externalTheme {
            lines.append("theme.external = \(externalTheme.serialized)")
        }
        for key in displayThemes.keys.sorted() {
            if let spec = displayThemes[key] {
                lines.append("theme.\(key) = \(spec.serialized)")
            }
        }
        lines.append("display.built-in = \(builtInAssignment.serialized)")
        lines.append("display.external = \(externalAssignment.serialized)")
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

    public var hasAnyAdaptiveTheme: Bool {
        themeSpec.isAdaptive
            || (builtInTheme?.isAdaptive == true)
            || (externalTheme?.isAdaptive == true)
            || displayThemes.values.contains(where: \.isAdaptive)
    }

    public func resolveThemeSpec(displayUUID: String?, isBuiltIn: Bool) -> ThemeSpec {
        if let uuid = displayUUID, let spec = displayThemes[Self.normalize(uuid)] { return spec }
        if isBuiltIn, let builtInTheme { return builtInTheme }
        if !isBuiltIn, let externalTheme { return externalTheme }
        return themeSpec
    }

    public func resolveThemeKey(displayUUID: String?, isBuiltIn: Bool, isDarkAppearance: Bool) -> String {
        resolveThemeSpec(displayUUID: displayUUID, isBuiltIn: isBuiltIn)
            .resolve(isDarkAppearance: isDarkAppearance)
    }

    public mutating func setTheme(_ spec: ThemeSpec, forDisplayUUID uuid: String) {
        displayThemes[Self.normalize(uuid)] = spec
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
