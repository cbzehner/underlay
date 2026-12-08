import Darwin
import Dispatch
import Foundation

public enum DisplayLayout: String, CaseIterable, Equatable, Codable, Sendable {
    case off, horizon, canvas

    public var label: String {
        switch self {
        case .off: return "Off"
        case .horizon: return "Horizon"
        case .canvas: return "Canvas"
        }
    }
}

public struct UnderlayConfig: Equatable, Codable, Sendable {
    public var intervalAcMs: Int
    public var intervalBatteryMs: Int
    public var pauseOnLowPower: Bool
    public var hideInScreenCapture: Bool
    public var builtInLayout: DisplayLayout
    public var externalLayout: DisplayLayout
    public var displayLayouts: [String: DisplayLayout]

    public init(
        intervalAcMs: Int = 2_000, intervalBatteryMs: Int = 15_000,
        pauseOnLowPower: Bool = true, hideInScreenCapture: Bool = false,
        builtInLayout: DisplayLayout = .horizon, externalLayout: DisplayLayout = .horizon,
        displayLayouts: [String: DisplayLayout] = [:]
    ) {
        self.intervalAcMs = min(60_000, max(500, intervalAcMs))
        self.intervalBatteryMs = min(120_000, max(2_000, intervalBatteryMs))
        self.pauseOnLowPower = pauseOnLowPower
        self.hideInScreenCapture = hideInScreenCapture
        self.builtInLayout = builtInLayout
        self.externalLayout = externalLayout
        self.displayLayouts = [:]
        for key in displayLayouts.keys.sorted() {
            self.displayLayouts[Self.normalize(key)] = displayLayouts[key]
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
            case "layout.built-in":
                if let layout = DisplayLayout(rawValue: value) { config.builtInLayout = layout }
            case "layout.external":
                if let layout = DisplayLayout(rawValue: value) { config.externalLayout = layout }
            default:
                if key.hasPrefix("layout."), let layout = DisplayLayout(rawValue: value) {
                    let uuid = normalize(String(key.dropFirst("layout.".count)))
                    if !uuid.isEmpty { config.displayLayouts[uuid] = layout }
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
            "layout.built-in = \(builtInLayout.rawValue)",
            "layout.external = \(externalLayout.rawValue)",
        ]
        for key in displayLayouts.keys.sorted() {
            if let layout = displayLayouts[key] { lines.append("layout.\(key) = \(layout.rawValue)") }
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

    public func resolveLayout(displayUUID: String?, isBuiltIn: Bool) -> DisplayLayout {
        if let uuid = displayUUID, let layout = displayLayouts[Self.normalize(uuid)] { return layout }
        return isBuiltIn ? builtInLayout : externalLayout
    }

    public mutating func setLayout(_ layout: DisplayLayout, forDisplayUUID uuid: String) {
        displayLayouts[Self.normalize(uuid)] = layout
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
